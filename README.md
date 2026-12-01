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
