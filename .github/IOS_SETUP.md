# iOS yayın kurulumu (Mac gerektirmez)

Workflow: `.github/workflows/ios.yml` (macos-26 runner, Xcode 26). Elle çalışır (Actions > "iOS release" > Run workflow).
Secret yoksa sadece imzasız derleme kontrolü yapar; secret'lar varsa imzalı App Store IPA üretir, istenirse TestFlight'a yükler.

## 1) Apple Developer portal (developer.apple.com > Certificates, IDs & Profiles)
1. **Identifiers** > + > App IDs > App > Bundle ID (Explicit): `com.cynorra.apexminirally`. Capability: **Sign In with Apple** işaretli (Enable as a primary App ID).
2. **Team ID**: Membership details sayfasında 10 karakterli kod -> secret `IOS_TEAM_ID`.
3. **Distribution sertifikası** (Windows'ta Git Bash ile):
   ```
   openssl genrsa -out ios_dist.key 2048
   openssl req -new -key ios_dist.key -out ios_dist.csr -subj "/emailAddress=EMAIL/CN=Cynora/C=TR"
   ```
   Portal > Certificates > + > **Apple Distribution** > `ios_dist.csr` yükle > `distribution.cer` indir, sonra:
   ```
   openssl x509 -inform der -in distribution.cer -out distribution.pem
   openssl pkcs12 -export -legacy -inkey ios_dist.key -in distribution.pem -out ios_dist.p12 -passout pass:BIR_SIFRE
   base64 -w0 ios_dist.p12 > ios_dist.p12.b64
   ```
   (`-legacy` macOS keychain'in p12'yi okuyabilmesi için şart. `ios_dist.key` ve `.p12` dosyalarını güvenli sakla, repoya koyma.)
4. **Provisioning profile**: Profiles > + > **App Store Connect** (Distribution) > App ID = com.cynorra.apexminirally > sertifikayı seç > indir (`.mobileprovision`) > `base64 -w0 x.mobileprovision`.

## 2) App Store Connect
1. My Apps > + > New App: iOS, ad, dil, Bundle ID = com.cynorra.apexminirally, SKU (örn. apexminirally).
2. Users and Access > Integrations > App Store Connect API > Team Keys > + (rol: **App Manager**). `.p8` dosyasını bir kez indirebilirsin. Key ID ve Issuer ID'yi not al.

## 3) GitHub secrets (repo > Settings > Secrets and variables > Actions)
| Secret | Değer |
|---|---|
| IOS_TEAM_ID | Apple Team ID |
| IOS_CERT_P12_BASE64 | ios_dist.p12 base64 |
| IOS_CERT_PASSWORD | p12 şifresi |
| IOS_PROVISION_PROFILE_BASE64 | .mobileprovision base64 |
| APPSTORE_API_KEY_ID | API Key ID |
| APPSTORE_API_ISSUER_ID | Issuer ID |
| APPSTORE_API_KEY_P8_BASE64 | AuthKey_XXXX.p8 base64 |

## 4) AdMob (iOS reklamları)
Gerçek iOS ID'leri kodda (scripts/ads.gd `_ADMOB_IDS_IOS`, project.godot `admob/general/ios/app_id`).
- **TestFlight'ta reklamlara tıklamadan önce** iPhone'unu AdMob > Settings > Test devices'a ekle (geçersiz trafik riski).
- AdMob > Privacy & messaging'den GDPR ve ATT (IDFA) mesajlarını iOS uygulaması için oluştur.
- App Store'da yayınlanınca AdMob'da uygulamayı mağaza kaydına bağla.

## Giriş (Apple / Google / e-posta)
`scripts/ios_auth.gd` Firebase'e REST ile bağlanır (Android ile aynı proje ve Firestore yapısı); `ios/native/MiniRallyAuth.m`
yalnızca giriş pencerelerini açar, `scripts/patch_ios_auth.py` onu Xcode projesine ekler. Firebase'de iOS uygulaması
ve Apple sağlayıcısı açık. Eksik: hesap silerken Apple token iptali (Sign in with Apple anahtarı gerekir).

## 5) Çalıştırma
Workflow yalnızca `ios-build` dalında olduğu için elle çalıştırma düğmesi çıkmaz: commit mesajında `[testflight]`
geçen bir push, imzalı build'i TestFlight'a yükler.
Run workflow > `upload_testflight` işaretli. Build 10-30 dk içinde TestFlight'ta işlenir; iPhone'da TestFlight uygulamasıyla test et.
Her build'de CFBundleVersion = GitHub run numarası (otomatik artar). Sürüm adı export_presets.cfg `application/short_version`.
