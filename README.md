# zig_search_cli

빠른 재귀 파일 검색과 읽기 쉬운 ANSI 출력에 집중한 Zig 기반 CLI 검색 도구

## 데모 소개

`zig_search_cli`는 디렉터리와 키워드를 입력받아 하위 파일을 재귀적으로 순회하고, 일치하는 줄만 파일 단위로 묶어서 출력합니다. 결과 화면은 파일명, 줄 번호, 키워드 하이라이트를 분명하게 분리해 한 번에 읽히도록 구성했습니다.

실행 예시:

```bash
zig build run -- examples/demo_workspace search
```

예상 출력 예시:

```text
zig_search_cli  root examples\demo_workspace  keyword search
------------------------------------------------------------------------
FILE docs\notes.md
      3 | The search command should highlight every search hit.
      4 | Keep the search output clean and easy to scan.
      5 | This note exists so the demo search has nested content.

FILE logs\app.log
      1 | [INFO] Starting search worker
      2 | [INFO] search index warmed in 4ms
      3 | [DEBUG] Rendering search result preview
      4 | [INFO] search completed successfully

FILE src\main.txt
      2 |     // This sample makes the search output easier to showcase.
      3 |     const mode = "search";
      4 |     print("search pipeline ready");

DONE  3 files scanned | 3 matching files | 10 matching lines | 5.25 ms
```

## 스크린샷

아래 이미지는 로컬 프리뷰 페이지를 만든 뒤 `repo-shot` 워크플로로 캡처한 실제 README용 스크린샷입니다.

### 검색 결과 화면

파일별 그룹, 줄 번호, 키워드 하이라이트, 실행 요약이 한 화면에 정리된 기본 검색 결과 화면입니다.

![검색 결과 화면](assets/screenshots/search-result.png)

### 진행 상태 화면

`--progress` 옵션을 켰을 때 현재 스캔 위치와 누적 매치 수를 보여주는 진행 상태 화면입니다.

![진행 상태 화면](assets/screenshots/progress-mode.png)

## 기술 스택

- Zig 0.15.2
- Zig 표준 라이브러리 기반 파일 순회와 파일 IO
- `std.fs.Dir.walk` 기반 재귀 탐색
- `std.io.tty` 기반 ANSI 색상 출력
- README 스크린샷 캡처용 Playwright 기반 `repo-shot` 워크플로

## 성능 중심 설명

이 프로젝트는 불필요한 추상화를 줄이고, 파일을 줄 단위로 직접 스캔하는 방식에 집중했습니다. 디렉터리 전체를 메모리에 올리거나 검색 인덱스를 따로 만들지 않기 때문에 구조가 단순하고 실행 비용도 예측하기 쉽습니다.

또한 검색 전에 파일 앞부분을 빠르게 확인해 바이너리 파일을 걸러내고, 지나치게 긴 줄은 제한해서 메모리 사용이 비정상적으로 커지지 않도록 했습니다. 결과적으로 일반적인 텍스트 검색 작업에서 빠른 반응성과 안정적인 출력 품질을 함께 가져가는 구성을 목표로 했습니다.

## 주요 기능

- 디렉터리 재귀 검색
- 키워드가 포함된 줄만 출력
- 파일별 그룹화된 결과 표시
- ANSI 색상 기반 키워드 하이라이트
- 줄 번호 출력
- 실행 요약 통계 출력
- `--progress` 옵션을 통한 진행 상태 표시
- 바이너리 파일 자동 스킵

## 실행 방법

Zig 0.15.2 환경에서 아래 명령으로 실행할 수 있습니다.

```bash
zig build run -- <dir> <keyword>
```

진행 상태를 함께 보고 싶다면:

```bash
zig build run -- --progress <dir> <keyword>
```

## 예제 명령어

```bash
zig build run -- examples/demo_workspace search
zig build run -- --progress examples/demo_workspace search
zig build run -- src print
```

## 앞으로의 개선 아이디어

- 대소문자 무시 검색 옵션
- include/exclude 패턴 지원
- 대규모 디렉터리용 병렬 스캔
- JSON 출력 모드
- 더 정교한 바이너리 파일 판별
