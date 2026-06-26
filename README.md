# X32 Control (Android)

Behringer **X32 / M32** 디지털 콘솔을 **갤럭시탭 등 안드로이드**에서 무료로 제어하는 앱.
공식 무료 앱은 데스크탑(X32-Edit)·아이패드(X32-Mix)만 있고, 안드로이드는 유료(Mixing Station)뿐이라 직접 만든 버전.

## 동작 원리
X32는 **OSC** 메시지를 **UDP 포트 10023** 으로 주고받아 제어한다. 앱이 같은 와이파이망에서 콘솔 IP로 직접 통신.
- 채널 페이더 `/ch/NN/mix/fader` (float 0~1)
- 채널 뮤트 `/ch/NN/mix/on` (int 1=ON, 0=뮤트)
- 메인 페이더 `/main/st/mix/fader` (float 0~1)
- `/xremote` 주기 전송 → 콘솔의 변경값 수신, 연결 시 현재값 동기화

## v1 (MVP) 기능
- 콘솔 IP 입력 → 연결/끊기
- 채널 1~32 페이더 + ON/MUTE
- 메인 페이더
- 연결 시 콘솔 현재 상태로 슬라이더 동기화

> 다음(v2 후보): dB 눈금 페이더, 레벨 미터, EQ/다이내믹, 버스 보내기, 씬 저장.

## 빌드 (클라우드 자동)
로컬에 개발도구 설치 불필요. GitHub에 올리면 **Actions가 APK를 자동 빌드**한다.
- 워크플로: `.github/workflows/build-apk.yml`
- 결과물: Actions 실행 → Artifacts의 `x32control-apk` (`app-release.apk`)
- 골격은 CI에서 `flutter create` 로 생성하고 `app_lib/main.dart`·`app_pubspec.yaml` 을 덮어써 빌드.

## 설치 (갤럭시탭)
1. Actions에서 `app-release.apk` 다운로드 → 탭으로 전송
2. 탭: 설정 → 보안 → "출처를 알 수 없는 앱 설치" 허용
3. APK 탭해서 설치 → 앱 실행 → 콘솔 IP 입력 → 연결

## 구조
```
app_lib/main.dart            앱 본체(OSC + 믹서 UI)
app_pubspec.yaml             패키지 설정
.github/workflows/build-apk.yml  클라우드 빌드
```
