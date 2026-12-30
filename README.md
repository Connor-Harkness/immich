<p align="center"> 
  <br/>
  <a href="https://opensource.org/license/agpl-v3"><img src="https://img.shields.io/badge/License-AGPL_v3-blue.svg?color=3F51B5&style=for-the-badge&label=License&logoColor=000000&labelColor=ececec" alt="License: AGPLv3"></a>
  <a href="https://discord.immich.app">
    <img src="https://img.shields.io/discord/979116623879368755.svg?label=Discord&logo=Discord&style=for-the-badge&logoColor=000000&labelColor=ececec" alt="Discord"/>
  </a>
  <br/>
  <br/>
</p>

<p align="center">
<img src="design/immich-logo-stacked-light.svg" width="300" title="Login With Custom URL">
</p>
<h3 align="center">High performance self-hosted photo and video management solution</h3>
<br/>
<a href="https://immich.app">
<img src="design/immich-screenshots.png" title="Main Screenshot">
</a>
<br/>

<p align="center">
  <a href="readme_i18n/README_ca_ES.md">Català</a>
  <a href="readme_i18n/README_es_ES.md">Español</a>
  <a href="readme_i18n/README_fr_FR.md">Français</a>
  <a href="readme_i18n/README_it_IT.md">Italiano</a>
  <a href="readme_i18n/README_ja_JP.md">日本語</a>
  <a href="readme_i18n/README_ko_KR.md">한국어</a>
  <a href="readme_i18n/README_de_DE.md">Deutsch</a>
  <a href="readme_i18n/README_nl_NL.md">Nederlands</a>
  <a href="readme_i18n/README_tr_TR.md">Türkçe</a>
  <a href="readme_i18n/README_zh_CN.md">简体中文</a>
  <a href="readme_i18n/README_zh_TW.md">正體中文</a>
  <a href="readme_i18n/README_uk_UA.md">Українська</a>
  <a href="readme_i18n/README_ru_RU.md">Русский</a>
  <a href="readme_i18n/README_pt_BR.md">Português Brasileiro</a>
  <a href="readme_i18n/README_sv_SE.md">Svenska</a>
  <a href="readme_i18n/README_ar_JO.md">العربية</a>
  <a href="readme_i18n/README_vi_VN.md">Tiếng Việt</a>
  <a href="readme_i18n/README_th_TH.md">ภาษาไทย</a>
</p>


> [!WARNING]
> ⚠️ Always follow [3-2-1](https://www.backblaze.com/blog/the-3-2-1-backup-strategy/) backup plan for your precious photos and videos!
> 
 

> [!NOTE]
> You can find the main documentation, including installation guides, at https://immich.app/.

## Links

- [Documentation](https://docs.immich.app/)
- [About](https://docs.immich.app/overview/introduction)
- [Installation](https://docs.immich.app/install/requirements)
- [Roadmap](https://immich.app/roadmap)
- [Demo](#demo)
- [Features](#features)
- [Translations](https://docs.immich.app/developer/translations)
- [Contributing](https://docs.immich.app/overview/support-the-project)

## Build this branch

These instructions build the self-hosted server, its web interface, and the Android app from this checkout.
They require Docker with Compose and BuildKit, Flutter 3.35.7, Java 17, the Android SDK (including SDK 35 and
NDK 28.2.13676358), and `make`. The server and mobile builds download dependencies.

On x86_64 CachyOS or another Arch-based distribution, run `scripts/install-build-deps.sh` as a regular
user to install the dependencies. It invokes `sudo` for a full system upgrade and package installation,
downloads Flutter and Android SDK tools, and prompts for Android SDK licenses. Follow its printed environment
and Docker instructions before building; it does not configure release signing.

### Server and web

From the repository root, create a local configuration if `docker/.env` does not already exist:

```bash
cp docker/example.env docker/.env
```

Edit `docker/.env`: set `UPLOAD_LOCATION` to a suitable local directory, change `DB_PASSWORD`, and add
`IMMICH_CHUNKED_UPLOAD_SIZE=8388608` to enable 8 MiB chunks. Chunking is disabled by default; see the
[environment variable documentation](docs/docs/install/environment-variables.md) for limits and cleanup details.

Build and start the server, web interface, machine learning, database, and Valkey. Explicitly enable BuildKit:

```bash
DOCKER_BUILDKIT=1 docker compose -f docker/docker-compose.prod.yml build immich-server immich-machine-learning
docker compose -f docker/docker-compose.prod.yml up -d --no-build immich-server immich-machine-learning
```

Docker Compose v2 and the Buildx plugin are required. The legacy builder processes unused build stages, including
the ARM64-only ARMNN stage, and can fail with `unsupported ELF machine number 183` on x86_64 even when building
the CPU image. Make sure `docker compose version` and `docker buildx version` work, then rerun the build command above.

The server Dockerfile builds and bundles the web interface in the same image. Open `http://localhost:2283`.
The Compose file stores photos and PostgreSQL data under `UPLOAD_LOCATION`; use a local filesystem for the
database, and back up existing data before upgrading. If using a reverse proxy, allow requests slightly larger
than the configured chunk size.

### Android APK

From the repository root:

```bash
cd mobile
flutter pub get
dart run easy_localization:generate -S ../i18n
dart run bin/generate_keys.dart
make pigeon
flutter build apk --debug
```

The installable debug APK is `mobile/build/app/outputs/flutter-apk/app-debug.apk`. Install it on an Android
device and enter the server URL reachable from that device, for example `http://<server-ip>:2283` (not
`localhost` on a separate phone). The debug app has a different application ID from the release app.

For a release APK, provide a signing keystore at `mobile/android/key.jks` and configure `keyAlias`,
`keyPassword`, and `storePassword` in the untracked `mobile/android/key.properties`, or set `ALIAS`,
`ANDROID_KEY_PASSWORD`, and `ANDROID_STORE_PASSWORD` in the environment. Keep these credentials private.
Then run `flutter build apk --release` from `mobile`; the output is
`mobile/build/app/outputs/flutter-apk/app-release.apk`.

## Demo

Access the demo [here](https://demo.immich.app). For the mobile app, you can use `https://demo.immich.app` for the `Server Endpoint URL`.

### Login credentials

| Email           | Password |
| --------------- | -------- |
| demo@immich.app | demo     |

## Features

| Features                                     | Mobile | Web |
| :------------------------------------------- | ------ | --- |
| Upload and view videos and photos            | Yes    | Yes |
| Auto backup when the app is opened           | Yes    | N/A |
| Prevent duplication of assets                | Yes    | Yes |
| Selective album(s) for backup                | Yes    | N/A |
| Download photos and videos to local device   | Yes    | Yes |
| Multi-user support                           | Yes    | Yes |
| Album and Shared albums                      | Yes    | Yes |
| Scrubbable/draggable scrollbar               | Yes    | Yes |
| Support raw formats                          | Yes    | Yes |
| Metadata view (EXIF, map)                    | Yes    | Yes |
| Search by metadata, objects, faces, and CLIP | Yes    | Yes |
| Administrative functions (user management)   | No     | Yes |
| Background backup                            | Yes    | N/A |
| Virtual scroll                               | Yes    | Yes |
| OAuth support                                | Yes    | Yes |
| API Keys                                     | N/A    | Yes |
| LivePhoto/MotionPhoto backup and playback    | Yes    | Yes |
| Support 360 degree image display             | No     | Yes |
| User-defined storage structure               | Yes    | Yes |
| Public Sharing                               | Yes    | Yes |
| Archive and Favorites                        | Yes    | Yes |
| Global Map                                   | Yes    | Yes |
| Partner Sharing                              | Yes    | Yes |
| Facial recognition and clustering            | Yes    | Yes |
| Memories (x years ago)                       | Yes    | Yes |
| Offline support                              | Yes    | No  |
| Read-only gallery                            | Yes    | Yes |
| Stacked Photos                               | Yes    | Yes |
| Tags                                         | No     | Yes |
| Folder View                                  | Yes    | Yes |

## Translations

Read more about translations [here](https://docs.immich.app/developer/translations).

<a href="https://hosted.weblate.org/engage/immich/">
<img src="https://hosted.weblate.org/widget/immich/immich/multi-auto.svg" alt="Translation status" />
</a>

## Repository activity

![Activities](https://repobeats.axiom.co/api/embed/9e86d9dc3ddd137161f2f6d2e758d7863b1789cb.svg "Repobeats analytics image")

## Star history

<a href="https://star-history.com/#immich-app/immich&type=date&legend=top-left">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=immich-app/immich&type=date&theme=dark" />
   <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=immich-app/immich&type=date" />
   <img alt="Star History Chart" src="https://api.star-history.com/svg?repos=immich-app/immich&type=date" width="100%" />
 </picture>
</a>

## Contributors

<a href="https://github.com/immich-app/immich/graphs/contributors">
  <img src="https://contrib.rocks/image?repo=immich-app/immich" width="100%"/>
</a>
