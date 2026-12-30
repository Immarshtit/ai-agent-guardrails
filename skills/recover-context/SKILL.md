---
name: recover-context
description: >-
  압축(/compact) 이후 컨텍스트 오염·지시 상충·누락된 사용자 결정을 저비용으로 점검하고 복구한다.
  사용자가 "rc", "RC", "리커버 컨텍스트", "Recover Context" 를 입력하거나 반복 압축 뒤 지시 이행이 흔들릴 때 사용한다.
  완전히 새로운 무관한 작업을 시작할 때는 쓰지 않는다.
---

# 경량 컨텍스트 리커버리 (Recover Context / RC)

`/compact` 를 여러 번 거친 뒤 옅어진 제약·사용자 결정을 **토큰 폭탄 없이** 복구하는 2단계 절차.
절대 `transcript.jsonl` · `transcript_full.jsonl` 전체를 메인 대화로 `read_file` 하지 않는다.

## 1단계: 저비용 1차 대조 (먼저 실행, ~500 토큰)
1. 현재 대화 아티팩트 폴더의 `session_state.md` 를 읽는다(없으면 건너뜀).
2. 진행 중인 프로젝트의 `HANDOFF.md` 또는 현재 작업 지시서 `.md` 의 핵심 부분(목표·경계·끝 조건)만 범위 읽기로 대조한다.
3. 현재 머릿속 작업 상태와 비교해 아래 3가지를 분류한다:
   - **오염**: 이미 버렸거나 끝난 갈래·실패한 접근이 남아 있는지
   - **상충**: 옛 규칙과 나중의 사용자 결정이 부딪치는지 (최신 사용자 결정·구체적 예외 우선)
   - **손실**: 빠진 경계(금지 파일·수정 금지 범위·승인 대기 항목·확정 수치)가 있는지

## 2단계: 선택적 기록 복구 (1단계에서 빠진·애매한 결정이 있을 때만)
- `transcript.jsonl` 전체 읽기 금지. 아래 둘 중 더 싼 쪽을 쓴다:
  1. **사용자 원문만 추출 (우선)**: `<Artifact Directory Path>\.system_generated\logs\transcript.jsonl` 에서 `"source":"USER_EXPLICIT"` 줄의 `step_index` 와 `content` 앞부분만 짧은 명령으로 추출해 확인한다.
  2. **긴 도구 결과·복잡한 결정 추적**: `research` 서브에이전트(`Model: "flash"`)에 `transcript.jsonl` 검색을 위임해 누락된 결정·확정 값만 5줄 이내 요약으로 돌려받는다.
     단, 비밀값·개인정보가 포함됐을 수 있는 대화 로그는 외부 모델에 넘기지 않고 로컬 원문 추출만 사용한다.

## 3단계: 정리 및 보고
1. 복구된 최신 상태(목표·금지 경계·수정 파일·확정 수치·남은 일)로 `session_state.md` 를 1~2 KB 이내로 덮어쓴다(`ArtifactMetadata: UserFacing=false, RequestFeedback=false`).
2. 사용자에게 한국어로 간결히 보고한다:
   - **확정 목표·규칙** (유지할 핵심)
   - **제거한 오염·상충** (있으면)
   - **복구한 누락 결정** (출처: `session_state.md` / `transcript.jsonl` step 번호)
   - **다음 1단계**

> 예방 팁: 압축할 때 `/compact <반드시 유지할 제약·결정>` 으로 핵심을 먼저 고정하면 RC 필요 빈도가 줄어든다.
