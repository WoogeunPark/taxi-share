-- 택시 동승 앱 DB 구조 (Supabase SQL Editor에서 한 번 실행)
-- 이전 데모용 rides 테이블은 지우고 새로 만든다.
drop table if exists public.notifications cascade;
drop table if exists public.ride_members cascade;
drop table if exists public.rides cascade;
drop table if exists public.profiles cascade;

-- 1) hd.com 메일만 가입 허용 (서버에서 막기: 앱을 우회해도 가입 불가)
create or replace function public.only_hd_email() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if split_part(lower(new.email), '@', 2) <> 'hd.com' then
    raise exception 'hd.com 메일만 가입할 수 있습니다';
  end if;
  return new;
end $$;
drop trigger if exists only_hd_email on auth.users;
create trigger only_hd_email before insert or update of email on auth.users
  for each row execute function public.only_hd_email();

-- 2) 회원 정보: 이름·회사·부서·직급 (본인만 등록·수정)
create table public.profiles (
  id         uuid primary key references auth.users on delete cascade,
  username   text unique check (username ~ '^[a-z0-9_.]{4,20}$'),   -- 로그인 아이디
  name       text not null check (length(name) between 1 and 20),
  company    text not null check (length(company) between 1 and 40),
  dept       text not null check (length(dept) between 1 and 40),
  title      text not null check (length(title) between 1 and 20),
  updated_at timestamptz not null default now()
);

-- 아이디로 로그인할 때 연결된 회사 메일을 찾아 준다 (모르는 아이디면 빈 값)
create or replace function public.login_email(p_username text) returns text
language sql stable security definer set search_path = '' as $$
  select u.email from auth.users u join public.profiles p on p.id = u.id
  where p.username = lower(trim(p_username))
$$;
revoke all on function public.login_email(text) from public;
grant execute on function public.login_email(text) to anon, authenticated;

-- 3) 모집글: 회원 정보가 있는 사람만 올릴 수 있다 (owner → profiles)
create table public.rides (
  id         bigint generated always as identity primary key,
  owner      uuid not null default auth.uid() references public.profiles on delete cascade,
  from_place text not null check (length(from_place) between 1 and 40),
  to_place   text not null check (length(to_place) between 1 and 40),
  depart_at  timestamptz not null,
  seats      int  not null check (seats between 2 and 4),
  fare       int  not null default 0 check (fare between 0 and 1000000),
  created_at timestamptz not null default now()
);

-- 4) 참여자: 누가 어느 택시에 탔는지 (한 사람이 같은 글에 두 번 못 탐)
create table public.ride_members (
  ride_id   bigint not null references public.rides on delete cascade,
  user_id   uuid   not null default auth.uid() references public.profiles on delete cascade,
  joined_at timestamptz not null default now(),
  primary key (ride_id, user_id)
);

-- 글을 올린 사람은 자동으로 첫 참여자
create or replace function public.owner_joins() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.ride_members (ride_id, user_id) values (new.id, new.owner);
  return new;
end $$;
create trigger owner_joins after insert on public.rides
  for each row execute function public.owner_joins();

-- 정원이 차면 더 못 탄다
create or replace function public.check_seats() returns trigger
language plpgsql security definer set search_path = '' as $$
declare cap int; cnt int;
begin
  select seats into cap from public.rides where id = new.ride_id for update;
  select count(*) into cnt from public.ride_members where ride_id = new.ride_id;
  if cnt >= cap then raise exception '이미 모집이 끝났습니다'; end if;
  return new;
end $$;
create trigger check_seats before insert on public.ride_members
  for each row execute function public.check_seats();

-- 5) 보안 규칙(RLS): 로그인한 사람만 보고, 자기 것만 고친다
alter table public.profiles     enable row level security;
alter table public.rides        enable row level security;
alter table public.ride_members enable row level security;

create policy "회원끼리 조회" on public.profiles     for select to authenticated using (true);
create policy "내 정보 등록"  on public.profiles     for insert to authenticated with check (id = (select auth.uid()));
create policy "내 정보 수정"  on public.profiles     for update to authenticated using (id = (select auth.uid())) with check (id = (select auth.uid()));

create policy "회원끼리 조회" on public.rides        for select to authenticated using (true);
create policy "내 글 등록"    on public.rides        for insert to authenticated with check (owner = (select auth.uid()));
create policy "내 글 삭제"    on public.rides        for delete to authenticated using (owner = (select auth.uid()));

create policy "회원끼리 조회" on public.ride_members for select to authenticated using (true);
create policy "나만 참여"     on public.ride_members for insert to authenticated with check (user_id = (select auth.uid()));
create policy "나만 취소"     on public.ride_members for delete to authenticated using (user_id = (select auth.uid()));

-- 6) 알림: 동승·모집 완료·취소·삭제는 관련된 사람에게, 내가 한 일(글 등록·동승 요청·취소·삭제)도 나에게
create table if not exists public.notifications (
  id         bigint generated always as identity primary key,
  user_id    uuid not null references public.profiles on delete cascade,
  ride_id    bigint references public.rides on delete set null,   -- 글이 지워져도 알림 기록은 남김
  kind       text not null check (kind in ('join', 'full', 'post', 'request', 'cancel', 'delete')),
  body       text not null,
  read       boolean not null default false,
  created_at timestamptz not null default now()
);
create index if not exists notifications_user_idx on public.notifications (user_id, created_at desc);

alter table public.notifications enable row level security;
create policy "내 알림 조회" on public.notifications for select to authenticated using (user_id = (select auth.uid()));
create policy "내 알림 읽음" on public.notifications for update to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy "내 알림 삭제" on public.notifications for delete to authenticated using (user_id = (select auth.uid()));
-- 등록 정책은 없음: 아래 트리거만 알림을 만들 수 있다

-- 노선 표시 문구 (예: GRC → 정자역 12/2 08:10)
create or replace function public.ride_label(r public.rides) returns text
language sql stable set search_path = '' as $$
  select r.from_place || ' → ' || r.to_place || ' ' || to_char(r.depart_at at time zone 'Asia/Seoul', 'FMMM/FMDD HH24:MI')
$$;

-- 동승: 작성자·기존 동승자에게 알림 + 요청한 본인에게도 알림
create or replace function public.notify_join() returns trigger
language plpgsql security definer set search_path = '' as $$
declare r public.rides; n int; who text; route text; is_full boolean;
begin
  select * into r from public.rides where id = new.ride_id;
  if new.user_id = r.owner then return new; end if;   -- 글 올릴 때 작성자 자동 참여는 제외
  select count(*) into n from public.ride_members where ride_id = new.ride_id;
  select name || ' ' || title into who from public.profiles where id = new.user_id;
  route := public.ride_label(r);
  is_full := n >= r.seats;
  insert into public.notifications (user_id, ride_id, kind, body)
  select m.user_id, r.id,
         case when is_full then 'full' else 'join' end,
         case when is_full then route || ' 모집이 완료됐어요. 마지막으로 ' || who || '님이 탔어요. (' || n || '/' || r.seats || '명)'
              else who || '님이 ' || route || ' 택시에 동승했어요. (' || n || '/' || r.seats || '명)' end
  from public.ride_members m
  where m.ride_id = r.id and m.user_id <> new.user_id;
  insert into public.notifications (user_id, ride_id, kind, body)
  values (new.user_id, r.id, 'request',
          route || ' 택시에 동승 요청했어요. (' || n || '/' || r.seats || '명' || case when is_full then ', 모집 완료' else '' end || ')');
  return new;
end $$;
drop trigger if exists notify_join on public.ride_members;
create trigger notify_join after insert on public.ride_members
  for each row execute function public.notify_join();

-- 동승 취소: 작성자·남은 동승자에게 알림 + 취소한 본인에게도 알림
create or replace function public.notify_leave() returns trigger
language plpgsql security definer set search_path = '' as $$
declare r public.rides; n int; who text; route text;
begin
  select * into r from public.rides where id = old.ride_id;
  if not found then return old; end if;                 -- 모집글 삭제로 함께 지워지는 경우는 제외
  if old.user_id = r.owner then return old; end if;
  if not exists (select 1 from public.profiles where id = old.user_id) then return old; end if;   -- 탈퇴로 지워지는 경우 제외
  select count(*) into n from public.ride_members where ride_id = r.id;
  select name || ' ' || title into who from public.profiles where id = old.user_id;
  route := public.ride_label(r);
  insert into public.notifications (user_id, ride_id, kind, body)
  select m.user_id, r.id, 'cancel', who || '님이 ' || route || ' 동승을 취소했어요. (' || n || '/' || r.seats || '명)'
  from public.ride_members m where m.ride_id = r.id;
  insert into public.notifications (user_id, ride_id, kind, body)
  values (old.user_id, r.id, 'cancel', route || ' 동승 요청을 취소했어요. (' || n || '/' || r.seats || '명)');
  return old;
end $$;
drop trigger if exists notify_leave on public.ride_members;
create trigger notify_leave after delete on public.ride_members
  for each row execute function public.notify_leave();

-- 모집글 등록: 올린 본인에게도 알림
create or replace function public.notify_post() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.notifications (user_id, ride_id, kind, body)
  values (new.owner, new.id, 'post', public.ride_label(new) || ' 모집글을 올렸어요. (' || new.seats || '명 모집)');
  return new;
end $$;
drop trigger if exists notify_post on public.rides;
create trigger notify_post after insert on public.rides
  for each row execute function public.notify_post();

-- 모집글 삭제: 타 있던 사람들에게 알림 + 작성자 본인에게도 알림
create or replace function public.notify_delete() returns trigger
language plpgsql security definer set search_path = '' as $$
declare who text; route text;
begin
  route := public.ride_label(old);
  select name || ' ' || title into who from public.profiles where id = old.owner;
  insert into public.notifications (user_id, ride_id, kind, body)
  select m.user_id, null, 'delete', coalesce(who, '작성자') || '님이 ' || route || ' 모집글을 삭제했어요. 동승도 함께 취소됐어요.'
  from public.ride_members m
  where m.ride_id = old.id and m.user_id <> old.owner
    and exists (select 1 from public.profiles p where p.id = m.user_id);
  if who is not null then   -- 탈퇴로 지워지는 경우엔 본인 기록 생략
    insert into public.notifications (user_id, ride_id, kind, body)
    values (old.owner, null, 'delete', route || ' 모집글을 삭제했어요.');
  end if;
  return old;
end $$;
drop trigger if exists notify_delete on public.rides;
create trigger notify_delete before delete on public.rides
  for each row execute function public.notify_delete();


-- 7) 새 글·참여·알림이 새로고침 없이 바로 보이게 (Realtime)
alter publication supabase_realtime add table public.rides, public.ride_members, public.notifications;

-- 8) 일행: 나를 포함해 함께 타는 사람 수(1~3명). 자리는 일행 수만큼 찬다.
alter table public.rides        add column if not exists party int not null default 1 check (party between 1 and 3);
alter table public.rides        drop constraint if exists rides_party_lt_seats;
alter table public.rides        add constraint rides_party_lt_seats check (party < seats);   -- 올릴 때 최소 1자리는 남아야
alter table public.ride_members add column if not exists party int not null default 1 check (party between 1 and 3);

-- 글을 올린 사람은 자기 일행과 함께 자동 참여
create or replace function public.owner_joins() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.ride_members (ride_id, user_id, party) values (new.id, new.owner, new.party);
  return new;
end $$;

-- 남은 자리보다 많은 일행은 못 탄다
create or replace function public.check_seats() returns trigger
language plpgsql security definer set search_path = '' as $$
declare cap int; cnt int;
begin
  select seats into cap from public.rides where id = new.ride_id for update;
  select coalesce(sum(party), 0) into cnt from public.ride_members where ride_id = new.ride_id;
  if cnt >= cap then raise exception '이미 모집이 끝났습니다'; end if;
  if cnt + new.party > cap then raise exception '남은 자리가 부족합니다 (남은 자리 %)', cap - cnt; end if;
  return new;
end $$;

-- "박우근 선임님" / "박우근 선임님 외 1명"
create or replace function public.member_label(uid uuid, party int) returns text
language sql stable set search_path = '' as $$
  select p.name || ' ' || p.title || '님' || case when party > 1 then ' 외 ' || (party - 1) || '명' else '' end
  from public.profiles p where p.id = uid
$$;

create or replace function public.notify_join() returns trigger
language plpgsql security definer set search_path = '' as $$
declare r public.rides; n int; who text; route text; is_full boolean;
begin
  select * into r from public.rides where id = new.ride_id;
  if new.user_id = r.owner then return new; end if;   -- 글 올릴 때 작성자 자동 참여는 제외
  select coalesce(sum(party), 0) into n from public.ride_members where ride_id = new.ride_id;
  who := public.member_label(new.user_id, new.party);
  route := public.ride_label(r);
  is_full := n >= r.seats;
  insert into public.notifications (user_id, ride_id, kind, body)
  select m.user_id, r.id,
         case when is_full then 'full' else 'join' end,
         case when is_full then route || ' 모집이 완료됐어요. 마지막으로 ' || who || '이 탔어요. (' || n || '/' || r.seats || '명)'
              else who || '이 ' || route || ' 택시에 동승했어요. (' || n || '/' || r.seats || '명)' end
  from public.ride_members m
  where m.ride_id = r.id and m.user_id <> new.user_id;
  insert into public.notifications (user_id, ride_id, kind, body)
  values (new.user_id, r.id, 'request',
          route || ' 택시에 동승 요청했어요. (' || case when new.party > 1 then '일행 포함 ' || new.party || '명, ' else '' end
          || n || '/' || r.seats || '명' || case when is_full then ', 모집 완료' else '' end || ')');
  return new;
end $$;

create or replace function public.notify_leave() returns trigger
language plpgsql security definer set search_path = '' as $$
declare r public.rides; n int; who text; route text;
begin
  select * into r from public.rides where id = old.ride_id;
  if not found then return old; end if;                 -- 모집글 삭제로 함께 지워지는 경우는 제외
  if old.user_id = r.owner then return old; end if;
  if not exists (select 1 from public.profiles where id = old.user_id) then return old; end if;   -- 탈퇴로 지워지는 경우 제외
  select coalesce(sum(party), 0) into n from public.ride_members where ride_id = r.id;
  who := public.member_label(old.user_id, old.party);
  route := public.ride_label(r);
  insert into public.notifications (user_id, ride_id, kind, body)
  select m.user_id, r.id, 'cancel', who || '이 ' || route || ' 동승을 취소했어요. (' || n || '/' || r.seats || '명)'
  from public.ride_members m where m.ride_id = r.id;
  insert into public.notifications (user_id, ride_id, kind, body)
  values (old.user_id, r.id, 'cancel', route || ' 동승 요청을 취소했어요. (' || n || '/' || r.seats || '명)');
  return old;
end $$;

create or replace function public.notify_post() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.notifications (user_id, ride_id, kind, body)
  values (new.owner, new.id, 'post', public.ride_label(new) || ' 모집글을 올렸어요. (' || new.party || '/' || new.seats || '명'
          || case when new.party > 1 then ', 일행 ' || (new.party - 1) || '명 포함' else '' end || ')');
  return new;
end $$;
-- 9) 일행 기능 제거: 한 사람이 한 자리. 같이 가는 동료도 각자 앱에서 동승 요청한다.
alter table public.rides        drop constraint if exists rides_party_check;
alter table public.rides        drop constraint if exists rides_party_lt_seats;
alter table public.rides        add constraint rides_party_check check (party = 1);
alter table public.ride_members drop constraint if exists ride_members_party_check;
alter table public.ride_members add constraint ride_members_party_check check (party = 1);

-- 10) 다른 사람의 아이디는 안 보이게: 아이디 목록 + 아이디→메일 조회로 회원 메일을 모으는 걸 막는다
revoke select on public.profiles from anon, authenticated;
grant select (id, name, company, dept, title, updated_at) on public.profiles to authenticated;
-- 내 정보(아이디 포함)는 이 함수로만 읽는다
create or replace function public.my_profile() returns public.profiles
language sql stable security definer set search_path = '' as $$
  select * from public.profiles where id = auth.uid()
$$;
revoke all on function public.my_profile() from public;
grant execute on function public.my_profile() to authenticated;

-- 11) 개인정보 수집·이용 동의 시각
alter table public.profiles add column if not exists agreed_at timestamptz;

-- 12) 만나는 곳 · 메모 (선택, 60자)
alter table public.rides add column if not exists note text check (length(note) <= 60);

-- 13) 회원 탈퇴: 본인 계정 삭제 (내 모집글·동승 기록·알림도 함께 지워진다)
create or replace function public.delete_me() returns void
language sql security definer set search_path = '' as $$
  delete from auth.users where id = auth.uid()
$$;
revoke all on function public.delete_me() from public;
grant execute on function public.delete_me() to authenticated;

-- 14) 성별 (같은 성별 매칭용)
alter table public.profiles add column if not exists gender text check (gender in ('M', 'F'));
grant select (gender) on public.profiles to authenticated;

-- 15) 모집글: 같은 성별끼리만 (기본 켜짐)
alter table public.rides add column if not exists same_gender boolean not null default true;

-- 알림 종류에 edit(모집글 수정) 추가
alter table public.notifications drop constraint if exists notifications_kind_check;
alter table public.notifications add constraint notifications_kind_check
  check (kind in ('join', 'full', 'post', 'request', 'cancel', 'delete', 'edit'));

-- 16) 신고: 운영자만 본다 (본인은 자기가 한 신고만 확인)
create table if not exists public.reports (
  id         bigint generated always as identity primary key,
  reporter   uuid not null default auth.uid() references public.profiles on delete cascade,
  target     uuid not null references public.profiles on delete cascade,
  ride_id    bigint references public.rides on delete set null,
  reason     text not null check (reason in ('spam', 'abuse', 'noshow', 'etc')),
  detail     text check (length(detail) <= 200),
  created_at timestamptz not null default now(),
  check (reporter <> target)
);
create unique index if not exists reports_once on public.reports (reporter, target, coalesce(ride_id, 0), reason);
alter table public.reports enable row level security;
create policy "신고 등록" on public.reports for insert to authenticated with check (reporter = (select auth.uid()));
create policy "내 신고 조회" on public.reports for select to authenticated using (reporter = (select auth.uid()));

-- 17) 차단: 차단한 사람의 글은 안 보이고, 서로의 글에 동승할 수 없다
create table if not exists public.blocks (
  blocker    uuid not null default auth.uid() references public.profiles on delete cascade,
  blocked    uuid not null references public.profiles on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker, blocked),
  check (blocker <> blocked)
);
alter table public.blocks enable row level security;
create policy "내 차단 조회" on public.blocks for select to authenticated using (blocker = (select auth.uid()));
create policy "차단하기"     on public.blocks for insert to authenticated with check (blocker = (select auth.uid()));
create policy "차단 해제"    on public.blocks for delete to authenticated using (blocker = (select auth.uid()));

-- 18) 노쇼 제한: 30일 안에 서로 다른 3명에게 노쇼 신고를 받으면 마지막 신고로부터 7일간 모집·동승 제한
create or replace function public.restricted_until(uid uuid) returns timestamptz
language sql stable security definer set search_path = '' as $$
  select case when count(distinct reporter) >= 3 then max(created_at) + interval '7 days' end
  from public.reports where target = uid and reason = 'noshow' and created_at > now() - interval '30 days'
$$;
revoke all on function public.restricted_until(uuid) from public;
create or replace function public.my_restriction() returns timestamptz
language sql stable security definer set search_path = '' as $$
  select r from public.restricted_until(auth.uid()) r where r > now()
$$;
revoke all on function public.my_restriction() from public;
grant execute on function public.my_restriction() to authenticated;

-- 19) 글 올리기 규칙: 제한 중 금지, 같은 성별 옵션엔 성별 필요, 미출발 글 3개·하루 10개, 같은 글 중복 금지
create or replace function public.check_post() returns trigger
language plpgsql security definer set search_path = '' as $$
declare g text; until timestamptz;
begin
  until := public.restricted_until(new.owner);
  if until > now() then raise exception '노쇼 신고가 쌓여 % 까지 모집글을 올릴 수 없어요', to_char(until at time zone 'Asia/Seoul', 'FMMM/FMDD HH24:MI'); end if;
  select gender into g from public.profiles where id = new.owner;
  if new.same_gender and g is null then raise exception '내 정보에서 성별을 먼저 선택해 주세요'; end if;
  if (select count(*) from public.rides where owner = new.owner and depart_at > now()) >= 3 then
    raise exception '아직 출발하지 않은 내 모집글은 3개까지 올릴 수 있어요'; end if;
  if (select count(*) from public.rides where owner = new.owner and created_at > now() - interval '1 day') >= 10 then
    raise exception '모집글은 하루에 10개까지 올릴 수 있어요'; end if;
  if exists (select 1 from public.rides where owner = new.owner and depart_at = new.depart_at
             and lower(from_place) = lower(new.from_place) and lower(to_place) = lower(new.to_place)) then
    raise exception '같은 시간·같은 노선의 내 모집글이 이미 있어요'; end if;
  return new;
end $$;
drop trigger if exists check_post on public.rides;
create trigger check_post before insert on public.rides for each row execute function public.check_post();

-- 20) 동승 규칙: 제한 중 금지, 차단 관계 금지, 같은 성별 옵션 확인 (글쓴이 자동 참여는 제외)
create or replace function public.check_join() returns trigger
language plpgsql security definer set search_path = '' as $$
declare r public.rides; mine text; host text; until timestamptz;
begin
  select * into r from public.rides where id = new.ride_id;
  if new.user_id = r.owner then return new; end if;
  until := public.restricted_until(new.user_id);
  if until > now() then raise exception '노쇼 신고가 쌓여 % 까지 동승할 수 없어요', to_char(until at time zone 'Asia/Seoul', 'FMMM/FMDD HH24:MI'); end if;
  if exists (select 1 from public.blocks where (blocker = r.owner and blocked = new.user_id) or (blocker = new.user_id and blocked = r.owner)) then
    raise exception '동승할 수 없는 모집글이에요'; end if;
  if r.same_gender then
    select gender into mine from public.profiles where id = new.user_id;
    select gender into host from public.profiles where id = r.owner;
    if mine is null then raise exception '내 정보에서 성별을 먼저 선택해 주세요'; end if;
    if mine is distinct from host then raise exception '같은 성별만 탈 수 있는 모집글이에요'; end if;
  end if;
  return new;
end $$;
drop trigger if exists check_join on public.ride_members;
create trigger check_join before insert on public.ride_members for each row execute function public.check_join();

-- 21) 모집글 수정: 작성자만, 출발 시간·인원·택시비·메모만 (노선·성별 옵션은 고정)
create policy "내 글 수정" on public.rides for update to authenticated
  using (owner = (select auth.uid())) with check (owner = (select auth.uid()));
revoke update on public.rides from anon, authenticated;
grant update (depart_at, seats, fare, note) on public.rides to authenticated;

create or replace function public.check_edit() returns trigger
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  select count(*) into n from public.ride_members where ride_id = new.id;
  if new.seats < n then raise exception '이미 탄 사람(%명)보다 인원을 줄일 수 없어요', n; end if;
  if new.depart_at is distinct from old.depart_at and new.depart_at < now() then raise exception '지난 시간으로는 바꿀 수 없어요'; end if;
  return new;
end $$;
drop trigger if exists check_edit on public.rides;
create trigger check_edit before update on public.rides for each row execute function public.check_edit();

create or replace function public.notify_edit() returns trigger
language plpgsql security definer set search_path = '' as $$
declare ch text := ''; who text; route text;
begin
  if new.depart_at is distinct from old.depart_at then
    ch := ch || ', 출발 ' || to_char(old.depart_at at time zone 'Asia/Seoul', 'FMMM/FMDD HH24:MI') || ' → ' || to_char(new.depart_at at time zone 'Asia/Seoul', 'FMMM/FMDD HH24:MI'); end if;
  if new.seats is distinct from old.seats then ch := ch || ', 인원 ' || old.seats || ' → ' || new.seats || '명'; end if;
  if new.fare is distinct from old.fare then ch := ch || ', 택시비 ' || old.fare || ' → ' || new.fare || '원'; end if;
  if new.note is distinct from old.note then ch := ch || ', 만나는 곳 "' || coalesce(new.note, '없음') || '"'; end if;
  if ch = '' then return new; end if;
  ch := substr(ch, 3);
  select name || ' ' || title into who from public.profiles where id = new.owner;
  route := new.from_place || ' → ' || new.to_place;
  insert into public.notifications (user_id, ride_id, kind, body)
  select m.user_id, new.id, 'edit', who || '님이 ' || route || ' 모집글을 바꿨어요: ' || ch
  from public.ride_members m where m.ride_id = new.id and m.user_id <> new.owner;
  insert into public.notifications (user_id, ride_id, kind, body)
  values (new.owner, new.id, 'edit', route || ' 모집글을 바꿨어요: ' || ch);
  return new;
end $$;
drop trigger if exists notify_edit on public.rides;
create trigger notify_edit after update on public.rides for each row execute function public.notify_edit();
