# Room Scan

이 프로젝트 폴더 안에서만 작업한다. 위데이 프로젝트의 코드, 데이터, 번들 ID, 서명 설정, 서버, 시뮬레이터 앱을 변경하지 않는다. 기존 RoomScan 스킴과 번들 ID, 개발 팀을 사용한다.

작업 전에 README.md를 읽는다. 아래 ECC 스킬은 .claude/skills에서 제공한다. 해당 단계 전에 SKILL.md를 읽어 적용한다. 자동 탐색이 안 되면 프로젝트 내 경로를 직접 읽는다.

- API 확인: documentation-lookup
- 화면과 상태 구성: swiftui-patterns
- 프레임 수집과 후처리: swift-concurrency-6-2, latency-critical-systems
- 순수 계산과 저장 경계 테스트: swift-protocol-di-testing
- 빌드와 확인: verification-loop

카메라·깊이 데이터는 기기 안에서 처리한다. 최종 보고는 한국어로 작성하고 빌드, 시뮬레이터, 실기기 결과를 구분한다.
