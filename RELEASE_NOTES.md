Oobleck is a personal anime player and manga reader for Windows, Android and iOS.

## New in 1.2.0
- Korean and imported subtitles now line themselves up with the stream's English subtitles, including when the
  timing differs before and after the opening. Press Undo on the message if it gets one wrong
- 한국어 자막과 직접 불러온 자막이 영어 자막에 맞춰 자동으로 싱크돼요 (오프닝 앞뒤로 차이가 달라도 돼요).
  잘못 맞췄으면 안내 메시지의 **실행 취소**를 누르세요

- Fixed: a dropped connection could mark an episode watched and jump to the next one
- Fixed: an episode synced from another device could say "episode not found"
- Fixed: a download cancelled while its subtitles were loading came back as finished
- Fixed: changing quality stopped Korean subtitles from turning on by themselves
- 수정: 연결이 끊기면 다 본 것으로 표시되고 다음 화로 넘어갈 수 있었어요
- 수정: 다른 기기에서 본 화가 "에피소드를 찾을 수 없음"으로 나올 수 있었어요
- 수정: 자막을 받는 중에 취소한 다운로드가 완료 상태로 되살아났어요
- 수정: 화질을 바꾸면 한국어 자막이 자동으로 켜지지 않았어요

## 1.1.2
- Video now carries on by itself after the connection drops or changes (Wi-Fi to mobile data): it waits for the
  network to come back and picks up where you were
- 연결이 끊기거나 바뀌어도(Wi-Fi → 모바일 데이터) 네트워크가 돌아오면 보던 곳부터 알아서 이어서 재생해요

## 1.1.1
- Sync now covers manga too: your library and categories, read chapters, bookmarks, where you stopped in each
  chapter, and removals from History. Sign in on each device (top right of Home) to share them
- 이제 만화도 동기화돼요: 서재와 카테고리, 읽은 화, 북마크, 각 화에서 읽던 곳, 기록에서 지운 것까지. 각 기기에서
  홈 오른쪽 위 **로그인**으로 로그인하세요

## 1.1.0
- New **Manga** tab (11toon): browse, a library that checks for new chapters, reading history, and chapter
  downloads for offline reading
- Reader with page-by-page and long-strip modes, an end-of-chapter card that leads on to the next chapter, optional
  page upscaling, and dimming
- Player: hold the right half of the screen to play at 2x for as long as you hold it
- Phones: brightness can go much darker than the phone itself allows, in the player and the reader
- Phones: a screen lock in the player, and bigger buttons on the player bar
- If 11toon moves to a new address, the app finds the new one by itself
- When a site can't be reached, the app now says why
- 새 **만화** 탭(11toon): 둘러보기, 새 화를 확인하는 서재, 읽은 기록, 오프라인으로 읽을 화 다운로드
- 한 장씩 보기와 세로 스크롤 보기, 화가 끝나면 다음 화로 이어지는 안내, 이미지 업스케일, 화면 어둡게
- 플레이어: 화면 오른쪽 절반을 누르고 있는 동안 2배속으로 재생
- 휴대폰: 휴대폰 최저 밝기보다 훨씬 어둡게 할 수 있어요 (플레이어와 만화 보기 모두)
- 휴대폰: 플레이어 화면 잠금, 더 큰 하단 버튼

## 1.0.2
- Fixed: double tap on phones always skipped forward, Sub/Dub switching restarted the episode, and the brightness
  could jump to full. Safer sign-in limits and steadier sync

## 1.0.1
- Fixed: resuming an episode said "Resumed at 13:46" but played from the start

## What's in it
- Streaming with server fallback, resume, auto-next and skip intro / outro
- Downloads for offline viewing (the **Downloaded** tab)
- Korean subtitles found and turned on automatically, with a sync offset (ms) saved per season
- Anime4K real-time upscaling
- Optional sync of watch history and the manga library between devices: tap **Sign in** at the top right of Home
  (user ID and password only)
- English and Korean UI, chosen on first launch (Settings > Language to change it)
- Picture modes Fit / Zoom to fill / Stretch for older 4:3 shows
- Manga reading from 11toon with a library, history and offline downloads

## Install
- **Windows**: download `oobleck-windows.zip`, unzip, run `oobleck.exe`
- **Android**: install `app-arm64-v8a-release.apk` (most phones). Allow "install unknown apps" for your browser or
  file manager when asked. Later versions install over it and keep your downloads and history
- **iOS**: `oobleck-ios-unsigned.ipa` must be signed with your own Apple ID by a sideloading tool such as AltStore or
  Sideloadly. With a free Apple ID the app has to be refreshed every 7 days

## 한국어
- 윈도우: `oobleck-windows.zip` 압축을 풀고 `oobleck.exe` 실행
- 안드로이드: `app-arm64-v8a-release.apk` 설치 (대부분의 휴대폰)
- iOS: AltStore나 Sideloadly로 `oobleck-ios-unsigned.ipa`를 본인 Apple ID로 서명해 설치 (무료 계정은 7일마다 갱신)
- 처음 실행할 때 언어를 고르고, 홈 오른쪽 위 **로그인**으로 기기 간 시청 기록을 동기화할 수 있어요
