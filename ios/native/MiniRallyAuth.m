// Native half of iOS sign-in. It only shows the Apple / Google sign-in sheets; everything
// else (Firebase, leaderboard) lives in scripts/ios_auth.gd.
//
// Bridge: the game writes Documents/ios_auth_request.json (user:// on iOS is Documents),
// this file answers in Documents/ios_auth_response.json. That keeps it free of Godot
// headers, so it is compiled by adding it to the exported Xcode project
// (scripts/patch_ios_auth.py).
#import <AuthenticationServices/AuthenticationServices.h>
#import <UIKit/UIKit.h>

@interface MiniRallyAuthBridge : NSObject <ASAuthorizationControllerDelegate,
    ASAuthorizationControllerPresentationContextProviding, ASWebAuthenticationPresentationContextProviding>
@property(nonatomic, strong) dispatch_source_t timer;
@property(nonatomic, strong) NSNumber *requestId;
@property(nonatomic, strong) ASWebAuthenticationSession *webSession;
@property(nonatomic, strong) ASAuthorizationController *appleController;
@end

@implementation MiniRallyAuthBridge

+ (void)load {
	dispatch_async(dispatch_get_main_queue(), ^{
		static MiniRallyAuthBridge *bridge;
		bridge = [MiniRallyAuthBridge new];
		[bridge start];
	});
}

- (NSString *)pathFor:(NSString *)name {
	NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
	return [docs stringByAppendingPathComponent:name];
}

// The system Apple logo, for the game's own "Sign in with Apple" button.
- (void)writeAppleLogo {
	UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:48 weight:UIImageSymbolWeightMedium];
	UIImage *logo = [[UIImage systemImageNamed:@"apple.logo" withConfiguration:config]
		imageWithTintColor:UIColor.whiteColor renderingMode:UIImageRenderingModeAlwaysOriginal];
	if (!logo) return;
	UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:logo.size];
	NSData *png = [renderer PNGDataWithActions:^(UIGraphicsImageRendererContext *context) {
		[logo drawAtPoint:CGPointZero];
	}];
	[png writeToFile:[self pathFor:@"apple_logo.png"] atomically:YES];
}

- (void)start {
	[self writeAppleLogo];
	// A request left over from a previous run must not open a sheet at launch.
	[NSFileManager.defaultManager removeItemAtPath:[self pathFor:@"ios_auth_request.json"] error:nil];
	self.timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
	dispatch_source_set_timer(self.timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 4, NSEC_PER_SEC / 10);
	__weak MiniRallyAuthBridge *weakSelf = self;
	dispatch_source_set_event_handler(self.timer, ^{ [weakSelf poll]; });
	dispatch_resume(self.timer);
}

- (void)poll {
	NSString *path = [self pathFor:@"ios_auth_request.json"];
	NSData *data = [NSData dataWithContentsOfFile:path];
	if (!data) return;
	NSDictionary *req = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
	if (![req isKindOfClass:NSDictionary.class]) return; // still being written
	[NSFileManager.defaultManager removeItemAtPath:path error:nil];
	self.requestId = req[@"id"];
	if ([req[@"action"] isEqual:@"apple"]) {
		[self startApple:req[@"nonce"]];
	} else if ([req[@"action"] isEqual:@"web"]) {
		[self startWeb:req[@"url"] scheme:req[@"scheme"]];
	}
}

- (void)reply:(NSDictionary *)values {
	NSMutableDictionary *out = [values mutableCopy];
	out[@"id"] = self.requestId ?: @0;
	NSData *data = [NSJSONSerialization dataWithJSONObject:out options:0 error:nil];
	[data writeToFile:[self pathFor:@"ios_auth_response.json"] atomically:YES];
}

- (void)replyError:(NSError *)error canceled:(BOOL)canceled {
	[self reply:@{@"ok" : @NO, @"canceled" : @(canceled), @"error" : error.localizedDescription ?: @"Sign-in failed"}];
}

- (UIWindow *)window {
	for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
		if (![scene isKindOfClass:UIWindowScene.class]) continue;
		for (UIWindow *w in ((UIWindowScene *)scene).windows) {
			if (w.isKeyWindow) return w;
		}
	}
	return UIApplication.sharedApplication.delegate.window;
}

#pragma mark - Apple

- (void)startApple:(NSString *)hashedNonce {
	ASAuthorizationAppleIDRequest *request = [[ASAuthorizationAppleIDProvider new] createRequest];
	request.requestedScopes = @[ ASAuthorizationScopeEmail ];
	request.nonce = hashedNonce;
	self.appleController = [[ASAuthorizationController alloc] initWithAuthorizationRequests:@[ request ]];
	self.appleController.delegate = self;
	self.appleController.presentationContextProvider = self;
	[self.appleController performRequests];
}

- (ASPresentationAnchor)presentationAnchorForAuthorizationController:(ASAuthorizationController *)controller {
	return [self window];
}

- (void)authorizationController:(ASAuthorizationController *)controller
		didCompleteWithAuthorization:(ASAuthorization *)authorization {
	ASAuthorizationAppleIDCredential *cred = (ASAuthorizationAppleIDCredential *)authorization.credential;
	NSString *token = [[NSString alloc] initWithData:cred.identityToken ?: [NSData data] encoding:NSUTF8StringEncoding];
	NSString *code = [[NSString alloc] initWithData:cred.authorizationCode ?: [NSData data] encoding:NSUTF8StringEncoding];
	[self reply:@{@"ok" : @YES, @"id_token" : token ?: @"", @"auth_code" : code ?: @""}];
}

- (void)authorizationController:(ASAuthorizationController *)controller didCompleteWithError:(NSError *)error {
	[self replyError:error canceled:error.code == ASAuthorizationErrorCanceled];
}

#pragma mark - Web (Google)

- (void)startWeb:(NSString *)url scheme:(NSString *)scheme {
	__weak MiniRallyAuthBridge *weakSelf = self;
	self.webSession = [[ASWebAuthenticationSession alloc]
			  initWithURL:[NSURL URLWithString:url]
		callbackURLScheme:scheme
		completionHandler:^(NSURL *callback, NSError *error) {
			dispatch_async(dispatch_get_main_queue(), ^{
				if (callback) {
					[weakSelf reply:@{@"ok" : @YES, @"callback_url" : callback.absoluteString}];
				} else {
					[weakSelf replyError:error canceled:error.code == ASWebAuthenticationSessionErrorCodeCanceledLogin];
				}
			});
		}];
	self.webSession.presentationContextProvider = self;
	if (![self.webSession start]) {
		[self reply:@{@"ok" : @NO, @"error" : @"Could not open the sign-in page"}];
	}
}

- (ASPresentationAnchor)presentationAnchorForWebAuthenticationSession:(ASWebAuthenticationSession *)session {
	return [self window];
}

@end
