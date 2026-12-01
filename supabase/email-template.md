# 인증 코드 메일 양식

Supabase 대시보드 › Authentication › Emails › Templates 에서 아래 두 양식을 바꾼다.
(커스텀 SMTP를 연결해야 양식을 고칠 수 있다.)

- **Confirm sign up**: 처음 가입하는 사람이 받는 메일
- **Magic link or OTP**: 이미 가입한 사람이 다시 로그인할 때 받는 메일

두 양식 모두 같은 내용으로 넣는다. `{{ .Token }}` 자리에 숫자 코드가 들어간다.

## Subject

```
[퇴근길 택시 동승] 인증 코드 {{ .Token }}
```

## Body (Source 탭에 붙여넣기)

```html
<h2>퇴근길 택시 동승 인증 코드</h2>
<p>앱 화면에 아래 코드를 입력하세요. 코드는 1시간 동안 한 번만 쓸 수 있어요.</p>
<p style="font-size:28px;font-weight:700;letter-spacing:4px">{{ .Token }}</p>
<p>직접 요청하지 않았다면 이 메일은 무시하세요.</p>
```
