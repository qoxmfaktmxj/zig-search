# zig_search_cli

Zig로 만든 빠르고 읽기 쉬운 CLI 파일 검색 도구입니다. ANSI 색상 출력, 키워드 하이라이트, 파일별 그룹 표시를 제공해 터미널에서 검색 결과를 깔끔하게 확인할 수 있습니다.

## 데모

`zig_search_cli`는 디렉터리와 키워드를 입력받아 하위 파일을 재귀적으로 탐색하고, 일치하는 줄을 파일 기준으로 묶어서 출력합니다. 기본 출력은 가독성에 집중되어 있고, `--progress` 옵션을 주면 큰 디렉터리를 검색할 때 진행 상태도 함께 볼 수 있습니다.

### CLI 출력 예시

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

![검색 출력](assets/terminal-search.svg)

![진행 상태 출력](assets/terminal-progress.svg)

## 기술 스택

- Zig 0.15.2
- `std.fs.Dir.walk` 기반 재귀 파일 순회
- Zig 표준 라이브러리 파일 IO
- `std.io.tty` 기반 ANSI 색상 처리

## 성능 중심 설명

구현은 의도적으로 작고 직접적인 구조를 유지했습니다. 디렉터리 전체를 메모리에 올리거나 별도 인덱스를 만들지 않고, 각 파일을 줄 단위로 순차 스캔합니다. 그래서 메모리 사용량을 낮게 유지하면서도 큰 디렉터리에서 빠르게 동작할 수 있습니다.

또한 텍스트가 아닌 바이너리 파일은 초기에 빠르게 걸러서 불필요한 읽기와 잡음 출력을 줄입니다. 매우 긴 줄은 상한을 두어 검색 도중 과도한 메모리 사용이 발생하지 않도록 했습니다.

## 주요 기능

- 디렉터리 재귀 검색
- 키워드 기반 줄 검색
- 파일별 그룹 출력
- 키워드 하이라이트
- 색상 적용된 파일명과 줄 번호 출력
- 검색 요약 통계 출력
- `--progress` 옵션을 통한 진행 상태 표시
- 바이너리 파일 자동 스킵

## 실행 방법

Zig 0.15.2를 설치한 뒤 아래처럼 실행하면 됩니다.

```bash
zig build run -- <dir> <keyword>
```

진행 상태까지 보고 싶다면:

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
- 스크립트 연동을 위한 JSON 출력 모드
- 더 정교한 바이너리 파일 판별
