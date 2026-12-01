# 가타부타 · 같이 타, 붙어 타

퇴근길·출장길 택시 동승 모집 앱.

같은 방향 동료와 택시비를 나눠 낸다.

- 회원가입: hd.com 메일 코드 인증 → 아이디·비밀번호·이름·회사·부서·직급
- 로그인: 아이디 + 비밀번호 (메일은 가입과 비밀번호 찾기 때 본인 확인용)

- 화면: `index.html` 한 파일 (GitHub Pages로 배포)
- DB·로그인: Supabase (`supabase/schema.sql`)

## 처음 설정

1. Supabase SQL Editor에서 `supabase/schema.sql` 실행
   - hd.com 외 메일 가입 차단, 회원 정보·모집글·참여자 테이블, 보안 규칙(RLS)
2. Authentication › Emails › SMTP Settings 에서 메일 발송 서버(SMTP) 연결
   - 기본 발송은 Supabase 팀원 주소로만, 시간당 2통까지라 실사용 불가
3. Authentication › Emails › Templates 를 `supabase/email-template.md` 대로 변경
   - 기본 양식은 링크만 보내므로 숫자 코드(`{{ .Token }}`)를 넣어야 한다
4. Authentication › Rate Limits 에서 시간당 메일 발송 수를 사용 인원에 맞게 조정

## 운영

- **신고 확인**: Supabase 대시보드 › Table Editor › `reports` (사유: spam 스팸·광고 / abuse 부적절 / noshow 노쇼 / etc 기타)
- **노쇼 제한**: 30일 안에 서로 다른 3명에게 노쇼 신고를 받으면 마지막 신고로부터 7일간 모집·동승 제한 (`restricted_until` 함수). 잘못된 신고는 `reports`에서 지우면 바로 풀린다
- **도배 제한**: 아직 출발하지 않은 내 모집글 3개, 하루 10개, 같은 시간·노선 중복 금지 (`check_post` 트리거)
- **같은 성별 매칭**: 모집글 `same_gender`가 켜져 있으면 작성자와 같은 성별만 동승 (`check_join` 트리거)
