-- =====================================================================
--  Powtórki — baza gry (Supabase / Postgres)
--  Wklej CAŁOŚĆ w Supabase → SQL Editor → New query → Run.
--  Skrypt można uruchamiać wielokrotnie (aktualizacje).
-- =====================================================================
create extension if not exists pgcrypto with schema extensions;

-- ---------- Katalog gry (wypełniany niżej, sekcja KATALOG) ----------
create table if not exists public.cat_levels(
  campaign text not null,          -- 'nauka:prawo/kol1' | 'loot'
  idx int not null,
  act int not null,
  boss boolean not null default false,
  final boolean not null default false,
  n int not null,                  -- rozmiar planszy N×N
  foe int not null,                -- liczba statków wroga
  cells int not null,              -- pola statków wroga
  primary key(campaign, idx)
);
create table if not exists public.cat_nauka(campaign text primary key, subject text not null, groups int not null);
create table if not exists public.cat_quiz(exam text primary key, n int not null);
create table if not exists public.cat_skins(id text primary key, rar text not null, price int not null, name text);
create table if not exists public.cat_ach(key text primary key, name text not null, info text not null, ord int not null default 0);

-- ---------- Dane graczy ----------
create table if not exists public.profiles(
  id uuid primary key references auth.users(id) on delete cascade,
  login text not null,
  nick text not null,
  emblem text not null default 'skull',
  avatar_v int not null default 0,
  is_admin boolean not null default false,
  created_at timestamptz not null default now(),
  nick_changed_at timestamptz
);
create unique index if not exists profiles_login_uq on public.profiles(lower(login));
create unique index if not exists profiles_nick_uq on public.profiles(lower(nick));

create table if not exists public.state(
  user_id uuid primary key references public.profiles(id) on delete cascade,
  gold bigint not null default 0,
  gold_earned bigint not null default 0,
  skins text[] not null default '{}',
  equip jsonb not null default '{}'::jsonb,
  nauka jsonb not null default '{}'::jsonb,
  loot jsonb not null default '{"unl":1,"stars":{}}'::jsonb,
  endless_won int not null default 0,
  prefs jsonb not null default '{}'::jsonb,
  stats jsonb not null default '{}'::jsonb,
  rev int not null default 0,
  updated_at timestamptz not null default now()
);

create table if not exists public.battles(
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  campaign text not null,          -- 'nauka:…' | 'loot' | 'endless'
  idx int,
  endless_lvl int,
  started_at timestamptz not null default now(),
  finished_at timestamptz,
  won boolean, asked int, correct int, stars int, gold int,
  chest_mul numeric, chest_opened boolean not null default false, chest_gold int, chest_skin text
);
create index if not exists battles_user_idx on public.battles(user_id, started_at desc);

create table if not exists public.quizzes(
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  exam text not null,
  started_at timestamptz not null default now(),
  finished_at timestamptz,
  asked int, correct int, golden int, gold int
);
create index if not exists quizzes_user_idx on public.quizzes(user_id, started_at desc);

create table if not exists public.achievements(
  user_id uuid not null references public.profiles(id) on delete cascade,
  key text not null,
  at timestamptz not null default now(),
  primary key(user_id, key)
);

-- piaskownica (tryb dev): wolny zapis, nigdy nie liczy się do rankingu
create table if not exists public.sandbox(
  user_id uuid primary key references public.profiles(id) on delete cascade,
  data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  constraint sandbox_size check (octet_length(data::text) < 400000)
);

-- ---------- Uprawnienia i RLS ----------
alter table public.profiles enable row level security;
alter table public.state enable row level security;
alter table public.battles enable row level security;
alter table public.quizzes enable row level security;
alter table public.achievements enable row level security;
alter table public.sandbox enable row level security;
alter table public.cat_levels enable row level security;
alter table public.cat_nauka enable row level security;
alter table public.cat_quiz enable row level security;
alter table public.cat_skins enable row level security;
alter table public.cat_ach enable row level security;

revoke all on public.profiles, public.state, public.battles, public.quizzes, public.achievements, public.sandbox,
  public.cat_levels, public.cat_nauka, public.cat_quiz, public.cat_skins, public.cat_ach from anon, authenticated;
grant select on public.cat_levels, public.cat_nauka, public.cat_quiz, public.cat_skins, public.cat_ach to anon, authenticated;
-- profiles: brak bezpośredniego odczytu (loginy nie wyciekają); nick/emblemat idą przez get_leaderboard i load_state
grant select on public.profiles, public.state, public.battles, public.quizzes, public.achievements to authenticated;
grant select, insert, update, delete on public.sandbox to authenticated;

drop policy if exists profiles_read on public.profiles;
create policy profiles_read on public.profiles for select to authenticated using (id = (select auth.uid()));
drop policy if exists state_own on public.state;
create policy state_own on public.state for select to authenticated using (user_id = (select auth.uid()));
drop policy if exists battles_own on public.battles;
create policy battles_own on public.battles for select to authenticated using (user_id = (select auth.uid()));
drop policy if exists quizzes_own on public.quizzes;
create policy quizzes_own on public.quizzes for select to authenticated using (user_id = (select auth.uid()));
drop policy if exists ach_own on public.achievements;
create policy ach_own on public.achievements for select to authenticated using (user_id = (select auth.uid()));
drop policy if exists sandbox_own on public.sandbox;
create policy sandbox_own on public.sandbox for all to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
do $$ declare t text; begin
  foreach t in array array['cat_levels','cat_nauka','cat_quiz','cat_skins','cat_ach'] loop
    execute format('drop policy if exists %I on public.%I', t||'_read', t);
    execute format('create policy %I on public.%I for select to anon, authenticated using (true)', t||'_read', t);
  end loop;
end $$;

-- ---------- Nowy gracz: profil + stan ----------
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_login text := coalesce(new.raw_user_meta_data->>'login', split_part(new.email,'@',1));
begin
  insert into public.profiles(id, login, nick) values (new.id, v_login, coalesce(nullif(new.raw_user_meta_data->>'nick',''), v_login));
  insert into public.state(user_id) values (new.id);
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users for each row execute function public.handle_new_user();

-- ---------- Pomocnicze ----------
create or replace function public._me() returns uuid language plpgsql stable set search_path = public as $$
declare u uuid := auth.uid(); begin
  if u is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  return u;
end $$;

create or replace function public.loot_gold(s int) returns int language sql immutable set search_path = public as $$ select 6 + 3*s $$;
create or replace function public.stars_for(lost numeric, acc numeric) returns int language sql immutable set search_path = public as $$
  select greatest(1, 3 - (lost > .15)::int - (lost > .45)::int - (acc < .9)::int - (acc < .7)::int) $$;

create or replace function public._total_stars(st public.state) returns int language sql stable set search_path = public as $$
  select coalesce((select sum(v::int) from jsonb_each_text(st.loot->'stars') as e(k,v)),0)
       + coalesce((select sum(v::int) from jsonb_each(st.nauka) as c(ck,cv), jsonb_each_text(c.cv->'stars') as e(k,v)),0)
$$;

create or replace function public._state_json(u uuid) returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'gold', s.gold, 'gold_earned', s.gold_earned, 'skins', to_jsonb(s.skins), 'equip', s.equip,
    'nauka', s.nauka, 'loot', s.loot, 'endless_won', s.endless_won, 'prefs', s.prefs, 'stats', s.stats,
    'rev', s.rev, 'stars_total', public._total_stars(s),
    'achievements', coalesce((select jsonb_agg(a.key order by a.at) from public.achievements a where a.user_id = u), '[]'::jsonb))
  from public.state s where s.user_id = u
$$;

create or replace function public._stat_add(st jsonb, k text, v numeric) returns jsonb language sql immutable set search_path = public as $$
  select jsonb_set(coalesce(st,'{}'::jsonb), array[k], to_jsonb(coalesce((st->>k)::numeric,0) + v), true) $$;
create or replace function public._stat_max(st jsonb, k text, v numeric) returns jsonb language sql immutable set search_path = public as $$
  select jsonb_set(coalesce(st,'{}'::jsonb), array[k], to_jsonb(greatest(coalesce((st->>k)::numeric,0), v)), true) $$;

create or replace function public._nauka_obj(n jsonb, c text) returns jsonb language sql immutable set search_path = public as $$
  select coalesce(n->c, '{}'::jsonb) || jsonb_build_object(
    'unl', coalesce((n->c->>'unl')::int, 1),
    'stars', coalesce(n->c->'stars', '{}'::jsonb),
    'read', coalesce(n->c->'read', '{}'::jsonb),
    'nied', coalesce(n->c->'nied', '{}'::jsonb)) $$;

-- osiągnięcia: zwraca nowo zdobyte klucze
create or replace function public._check_ach(u uuid) returns text[] language plpgsql security definer set search_path = public as $$
declare s public.state; st jsonb; got text[] := '{}'; k text; cond boolean; c record; nq int; three int;
begin
  select * into s from public.state where user_id = u;
  st := s.stats;
  select count(*) into nq from public.quizzes where user_id = u and finished_at is not null;
  three := coalesce((select count(*) from jsonb_each_text(s.loot->'stars') e(ek,ev) where ev::int = 3),0)
         + coalesce((select count(*) from jsonb_each(s.nauka) jn(ck,cv), jsonb_each_text(jn.cv->'stars') e(ek,ev) where ev::int = 3),0);
  for k, cond in select * from (values
    ('first_blood', coalesce((st->>'wins')::int,0) >= 1),
    ('wins10',      coalesce((st->>'wins')::int,0) >= 10),
    ('wins50',      coalesce((st->>'wins')::int,0) >= 50),
    ('sunk100',     coalesce((st->>'sunk')::int,0) >= 100),
    ('flawless',    coalesce((st->>'flawless')::int,0) >= 1),
    ('streak10',    coalesce((st->>'best_streak')::int,0) >= 10),
    ('golden10',    coalesce((st->>'golden')::int,0) >= 10),
    ('correct250',  coalesce((st->>'correct')::int,0) >= 250),
    ('correct1000', coalesce((st->>'correct')::int,0) >= 1000),
    ('stars3x10',   three >= 10),
    ('loot_done',   (s.loot->'stars') ? ((select max(idx) from public.cat_levels where campaign='loot')::text)),
    ('endless5',    s.endless_won >= 5),
    ('endless20',   s.endless_won >= 20),
    ('skins5',      coalesce(array_length(s.skins,1),0) >= 5),
    ('skin_hist',   exists(select 1 from public.cat_skins cs where cs.rar = 'h' and cs.id = any(s.skins))),
    ('quiz10',      nq >= 10),
    ('rich',        s.gold_earned >= 5000),
    ('sniper',      coalesce((st->>'asked')::int,0) >= 200 and coalesce((st->>'correct')::numeric,0) / greatest(1,(st->>'asked')::numeric) >= .9)
  ) v(key, ok) loop
    if cond and not exists(select 1 from public.achievements a where a.user_id = u and a.key = k) then
      insert into public.achievements(user_id, key) values (u, k); got := got || k;
    end if;
  end loop;
  for c in select cn.campaign, cn.subject from public.cat_nauka cn loop
    k := 'nauka:' || c.subject;
    if (s.nauka->c.campaign->'stars') ? ((select max(idx) from public.cat_levels where campaign = 'nauka:'||c.campaign)::text)
       and not exists(select 1 from public.achievements a where a.user_id = u and a.key = k) then
      insert into public.achievements(user_id, key) values (u, k); got := got || k;
    end if;
  end loop;
  return got;
end $$;

-- ---------- API dla gry (RPC) ----------
create or replace function public.load_state() returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := public._me(); p public.profiles;
begin
  select * into p from public.profiles where id = u;
  if not found then
    -- konto założone zanim uruchomiono skrypt: dotwórz profil z danych logowania
    insert into public.profiles(id, login, nick)
      select au.id, coalesce(au.raw_user_meta_data->>'login', split_part(au.email,'@',1)),
             coalesce(au.raw_user_meta_data->>'login', split_part(au.email,'@',1)) || case when exists(select 1 from public.profiles pp where lower(pp.nick) = lower(coalesce(au.raw_user_meta_data->>'login', split_part(au.email,'@',1)))) then '_' || substr(au.id::text,1,4) else '' end
      from auth.users au where au.id = u
      on conflict (id) do nothing;
    select * into p from public.profiles where id = u;
    if not found then raise exception 'no_profile'; end if;
  end if;
  insert into public.state(user_id) values (u) on conflict do nothing;
  return jsonb_build_object('profile', jsonb_build_object('id', p.id, 'login', p.login, 'nick', p.nick, 'emblem', p.emblem,
           'avatar_v', p.avatar_v, 'is_admin', p.is_admin, 'nick_changed_at', p.nick_changed_at),
         'state', public._state_json(u), 'server_time', now());
end $$;

create or replace function public.start_battle(p_campaign text, p_idx int, p_endless_lvl int default null) returns uuid
language plpgsql security definer set search_path = public as $$
declare u uuid := public._me(); s public.state; ex text; unl int; bid uuid; last timestamptz;
begin
  select * into s from public.state where user_id = u for update;
  select max(started_at) into last from public.battles where user_id = u;
  if last is not null and last > now() - interval '2 seconds' then raise exception 'too_fast'; end if;
  if p_campaign = 'endless' then
    if not ((s.loot->'stars') ? ((select max(idx) from public.cat_levels where campaign='loot')::text)) then raise exception 'locked'; end if;
    if p_endless_lvl is null or p_endless_lvl < 0 or p_endless_lvl > s.endless_won + 5 then raise exception 'bad_level'; end if;
  else
    if not exists(select 1 from public.cat_levels where campaign = p_campaign and idx = p_idx) then raise exception 'bad_level'; end if;
    if p_campaign = 'loot' then unl := coalesce((s.loot->>'unl')::int, 1);
    elsif p_campaign like 'nauka:%' then ex := substr(p_campaign, 7); unl := coalesce((s.nauka->ex->>'unl')::int, 1);
    else raise exception 'bad_campaign'; end if;
    if p_idx >= unl then raise exception 'locked'; end if;
  end if;
  insert into public.battles(user_id, campaign, idx, endless_lvl) values (u, p_campaign, p_idx, p_endless_lvl) returning id into bid;
  return bid;
end $$;

create or replace function public.finish_battle(p_id uuid, p_won boolean, p_asked int, p_correct int, p_lost int, p_total int,
  p_golden int default 0, p_sunk int default 0, p_streak int default 0) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := public._me(); b public.battles; s public.state; L public.cat_levels; dur numeric; acc numeric; lost numeric;
  v_stars int := 0; old int; mul numeric; v_gold int := 0; ggold int := 0; v_cm numeric; reward text; ex text; obj jsonb;
  nxt int; maxidx int; subj text; newach text[]; n int := 12; foe int := 20;
begin
  select * into b from public.battles where id = p_id and user_id = u for update;
  if not found then raise exception 'no_battle'; end if;
  if b.finished_at is not null then raise exception 'already_finished'; end if;
  if b.started_at < now() - interval '3 hours' then raise exception 'expired'; end if;
  if b.campaign <> 'endless' then select * into L from public.cat_levels where campaign = b.campaign and idx = b.idx; n := L.n; foe := L.foe; end if;
  dur := extract(epoch from now() - b.started_at);
  if p_asked < 0 or p_asked > 2*n*n + 20 or p_correct < 0 or p_correct > p_asked then raise exception 'bad_counts'; end if;
  if p_total < 1 or p_total > 20 or p_lost < 0 or p_lost > p_total then raise exception 'bad_fleet'; end if;
  if p_golden < 0 or p_golden > least(p_correct, 1 + p_asked/10) then raise exception 'bad_golden'; end if;
  if p_sunk < 0 or p_sunk > foe or p_streak < 0 or p_streak > p_asked then raise exception 'bad_counts'; end if;
  if p_won and (p_correct < 1 or p_sunk < foe) then raise exception 'bad_win'; end if;
  if dur < p_asked * 1.5 then raise exception 'too_fast'; end if;

  select * into s from public.state where user_id = u for update;
  acc := case when p_asked > 0 then p_correct::numeric / p_asked else 0 end;
  lost := p_lost::numeric / p_total;
  if p_won then v_stars := public.stars_for(lost, acc); end if;
  ggold := 20 * p_golden;

  if b.campaign = 'endless' then
    if p_won then v_cm := 1 + b.endless_lvl * .15; s.endless_won := s.endless_won + 1; end if;
  else
    if b.campaign = 'loot' then mul := 1; obj := s.loot; else mul := 3; ex := substr(b.campaign, 7); obj := public._nauka_obj(s.nauka, ex); end if;
    if p_won then
      old := coalesce((obj->'stars'->>b.idx::text)::int, 0);
      obj := jsonb_set(obj, array['stars', b.idx::text], to_jsonb(greatest(old, v_stars)), true);
      if L.boss then v_cm := mul * (case when v_stars > old then 1 else .25 end);
      else v_gold := round(mul * (case when v_stars > old then public.loot_gold(v_stars) - (case when old > 0 then public.loot_gold(old) * .75 else 0 end)
                                  else public.loot_gold(v_stars) * .25 end)); end if;
      select max(idx) into maxidx from public.cat_levels where campaign = b.campaign;
      nxt := b.idx + 2;
      if b.idx < maxidx and coalesce((obj->>'unl')::int, 1) < nxt then obj := jsonb_set(obj, '{unl}', to_jsonb(nxt), true); end if;
      if b.idx = maxidx then
        if b.campaign = 'loot' then reward := 'r_loot';
        else select subject into subj from public.cat_nauka where campaign = ex; reward := 'r_' || subj; end if;
        if not exists(select 1 from public.cat_skins where id = reward) or reward = any(s.skins) then reward := null; end if;
        if reward is not null then s.skins := s.skins || reward; end if;
      end if;
    end if;
    if b.campaign = 'loot' then s.loot := obj; else s.nauka := s.nauka || jsonb_build_object(ex, obj); end if;
  end if;

  s.gold := s.gold + v_gold + ggold; s.gold_earned := s.gold_earned + v_gold + ggold;
  s.stats := public._stat_add(s.stats, 'battles', 1);
  if p_won then s.stats := public._stat_add(s.stats, 'wins', 1); end if;
  if p_won and p_lost = 0 then s.stats := public._stat_add(s.stats, 'flawless', 1); end if;
  s.stats := public._stat_add(s.stats, 'asked', p_asked);
  s.stats := public._stat_add(s.stats, 'correct', p_correct);
  s.stats := public._stat_add(s.stats, 'golden', p_golden);
  s.stats := public._stat_add(s.stats, 'sunk', p_sunk);
  s.stats := public._stat_max(s.stats, 'best_streak', p_streak);
  update public.state set gold = s.gold, gold_earned = s.gold_earned, skins = s.skins, nauka = s.nauka, loot = s.loot,
    endless_won = s.endless_won, stats = s.stats, rev = rev + 1, updated_at = now() where user_id = u;
  update public.battles set finished_at = now(), won = p_won, asked = p_asked, correct = p_correct, stars = v_stars, gold = v_gold + ggold,
    chest_mul = v_cm where id = p_id;
  newach := public._check_ach(u);
  return jsonb_build_object('stars', v_stars, 'gold', v_gold, 'golden_gold', ggold, 'chest', v_cm is not null, 'chest_mul', v_cm,
    'reward', reward, 'ach', to_jsonb(newach), 'state', public._state_json(u));
end $$;

create or replace function public.open_chest(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := public._me(); b public.battles; s public.state; g int; x double precision; sk text := null; newach text[];
begin
  select * into b from public.battles where id = p_id and user_id = u for update;
  if not found then raise exception 'no_battle'; end if;
  if b.finished_at is null or not coalesce(b.won,false) or b.chest_mul is null then raise exception 'no_chest'; end if;
  if b.chest_opened then raise exception 'already_opened'; end if;
  select * into s from public.state where user_id = u for update;
  g := greatest(1, round(2 * public.loot_gold(coalesce(b.stars,1)) * b.chest_mul));
  x := random();
  if x < .01 then
    select id into sk from public.cat_skins where rar = 'h' and not (id = any(s.skins)) order by random() limit 1;
  elsif x < .0101 then
    select id into sk from public.cat_skins where rar not in ('h','q') and not (id = any(s.skins)) order by random() limit 1;
  end if;
  if sk is not null then
    update public.state set skins = skins || sk, rev = rev + 1, updated_at = now() where user_id = u; g := 0;
  else
    update public.state set gold = gold + g, gold_earned = gold_earned + g, rev = rev + 1, updated_at = now() where user_id = u;
  end if;
  update public.battles set chest_opened = true, chest_gold = g, chest_skin = sk where id = p_id;
  newach := public._check_ach(u);
  return jsonb_build_object('skin', sk, 'gold', g, 'ach', to_jsonb(newach), 'state', public._state_json(u));
end $$;

create or replace function public.start_quiz(p_exam text) returns uuid
language plpgsql security definer set search_path = public as $$
declare u uuid := public._me(); qid uuid; last timestamptz;
begin
  if not exists(select 1 from public.cat_quiz where exam = p_exam) then raise exception 'bad_exam'; end if;
  select max(started_at) into last from public.quizzes where user_id = u;
  if last is not null and last > now() - interval '2 seconds' then raise exception 'too_fast'; end if;
  insert into public.quizzes(user_id, exam) values (u, p_exam) returning id into qid;
  return qid;
end $$;

create or replace function public.finish_quiz(p_id uuid, p_asked int, p_correct int, p_golden int default 0) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := public._me(); q public.quizzes; n int; g int; dur numeric; st jsonb; newach text[];
begin
  select * into q from public.quizzes where id = p_id and user_id = u for update;
  if not found then raise exception 'no_quiz'; end if;
  if q.finished_at is not null then raise exception 'already_finished'; end if;
  select cq.n into n from public.cat_quiz cq where exam = q.exam;
  if p_asked < 1 or p_asked > n or p_correct < 0 or p_correct > p_asked then raise exception 'bad_counts'; end if;
  if p_golden < 0 or p_golden > least(p_correct, 1 + p_asked/10) then raise exception 'bad_golden'; end if;
  dur := extract(epoch from now() - q.started_at);
  if dur < p_asked * 1.5 then raise exception 'too_fast'; end if;
  g := round(p_correct * .75) + 20 * p_golden;
  select stats into st from public.state where user_id = u for update;
  st := public._stat_add(st, 'quiz_asked', p_asked);
  st := public._stat_add(st, 'quiz_correct', p_correct);
  st := public._stat_add(st, 'golden', p_golden);
  update public.state set gold = gold + g, gold_earned = gold_earned + g, stats = st, rev = rev + 1, updated_at = now() where user_id = u;
  update public.quizzes set finished_at = now(), asked = p_asked, correct = p_correct, golden = p_golden, gold = g where id = p_id;
  newach := public._check_ach(u);
  return jsonb_build_object('gold', g, 'ach', to_jsonb(newach), 'state', public._state_json(u));
end $$;

create or replace function public.mark_read(p_exam text, p_group int) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := public._me(); s public.state; obj jsonb;
begin
  if not exists(select 1 from public.cat_nauka where campaign = p_exam and p_group >= 0 and p_group < groups) then raise exception 'bad_group'; end if;
  select * into s from public.state where user_id = u for update;
  obj := public._nauka_obj(s.nauka, p_exam);
  obj := jsonb_set(obj, array['read', p_group::text], '1'::jsonb, true);
  update public.state set nauka = nauka || jsonb_build_object(p_exam, obj), rev = rev + 1, updated_at = now() where user_id = u;
  return public._state_json(u);
end $$;

create or replace function public.finish_nied(p_exam text, p_group int, p_asked int, p_correct int) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := public._me(); s public.state; obj jsonb; pass boolean;
begin
  if not exists(select 1 from public.cat_nauka where campaign = p_exam and p_group >= 0 and p_group < groups) then raise exception 'bad_group'; end if;
  if p_asked < 0 or p_asked > 10 or p_correct < 0 or p_correct > p_asked then raise exception 'bad_counts'; end if;
  pass := p_correct >= least(4, p_asked);
  select * into s from public.state where user_id = u for update;
  if pass then
    obj := public._nauka_obj(s.nauka, p_exam);
    obj := jsonb_set(obj, array['nied', p_group::text], '1'::jsonb, true);
    s.nauka := s.nauka || jsonb_build_object(p_exam, obj);
  end if;
  update public.state set nauka = s.nauka, stats = public._stat_add(public._stat_add(stats,'asked',p_asked),'correct',p_correct),
    rev = rev + 1, updated_at = now() where user_id = u;
  return jsonb_build_object('pass', pass, 'state', public._state_json(u));
end $$;

create or replace function public.buy_skin(p_skin text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := public._me(); s public.state; k public.cat_skins; newach text[];
begin
  select * into k from public.cat_skins where id = p_skin;
  if not found or k.rar = 'q' or k.price <= 0 then raise exception 'not_for_sale'; end if;
  select * into s from public.state where user_id = u for update;
  if p_skin = any(s.skins) then raise exception 'owned'; end if;
  if s.gold < k.price then raise exception 'no_gold'; end if;
  update public.state set gold = gold - k.price, skins = skins || p_skin, rev = rev + 1, updated_at = now() where user_id = u;
  newach := public._check_ach(u);
  return jsonb_build_object('ach', to_jsonb(newach), 'state', public._state_json(u));
end $$;

create or replace function public.set_equip(p_slot text, p_skin text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := public._me(); s public.state;
begin
  if p_slot not in ('map','me','foe') then raise exception 'bad_slot'; end if;
  select * into s from public.state where user_id = u for update;
  if p_skin is not null and not (p_skin = any(s.skins)) then raise exception 'not_owned'; end if;
  update public.state set equip = jsonb_set(equip, array[p_slot], coalesce(to_jsonb(p_skin), 'null'::jsonb), true),
    rev = rev + 1, updated_at = now() where user_id = u;
  return public._state_json(u);
end $$;

create or replace function public.set_prefs(p_prefs jsonb) returns boolean
language plpgsql security definer set search_path = public as $$
declare u uuid := public._me();
begin
  if jsonb_typeof(p_prefs) <> 'object' or octet_length(p_prefs::text) > 60000 then raise exception 'bad_prefs'; end if;
  update public.state set prefs = p_prefs, updated_at = now() where user_id = u;
  return true;
end $$;

create or replace function public.set_profile(p_nick text default null, p_emblem text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := public._me(); p public.profiles;
begin
  select * into p from public.profiles where id = u for update;
  if p_nick is not null and p_nick <> p.nick then
    p_nick := btrim(p_nick);
    if char_length(p_nick) < 3 or char_length(p_nick) > 20 or p_nick !~ '^[[:alnum:]ĄĆĘŁŃÓŚŹŻąćęłńóśźż _.-]+$' then raise exception 'bad_nick'; end if;
    if p.nick_changed_at is not null and p.nick_changed_at > now() - interval '7 days' then raise exception 'nick_cooldown'; end if;
    if exists(select 1 from public.profiles where lower(nick) = lower(p_nick) and id <> u) then raise exception 'nick_taken'; end if;
    update public.profiles set nick = p_nick, nick_changed_at = now() where id = u;
  end if;
  if p_emblem is not null then
    if char_length(p_emblem) > 40 or p_emblem !~ '^[a-z0-9_:-]+$' then raise exception 'bad_emblem'; end if;
    update public.profiles set emblem = p_emblem where id = u;
  end if;
  return (select jsonb_build_object('nick', nick, 'emblem', emblem, 'avatar_v', avatar_v, 'nick_changed_at', nick_changed_at) from public.profiles where id = u);
end $$;

create or replace function public.set_avatar(p_on boolean) returns int
language plpgsql security definer set search_path = public as $$
declare u uuid := public._me(); v int;
begin
  update public.profiles set avatar_v = case when p_on then greatest(avatar_v, 0) + 1 else 0 end where id = u returning avatar_v into v;
  return v;
end $$;

create or replace function public.login_taken(p_login text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.profiles where lower(login) = lower(p_login) or lower(nick) = lower(p_login)) $$;

create or replace function public.sandbox_get() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce((select data from public.sandbox where user_id = auth.uid()), '{}'::jsonb) $$;

create or replace function public.sandbox_set(p_data jsonb) returns boolean
language plpgsql security definer set search_path = public as $$
declare u uuid := public._me();
begin
  if jsonb_typeof(p_data) <> 'object' or octet_length(p_data::text) > 400000 then raise exception 'bad_sandbox'; end if;
  insert into public.sandbox(user_id, data, updated_at) values (u, p_data, now())
    on conflict (user_id) do update set data = excluded.data, updated_at = now();
  return true;
end $$;

-- ranking: tylko zapis legit (tabela state); piaskownica nigdy tu nie trafia
create or replace function public.get_leaderboard(p_sort text default 'stars', p_limit int default 50)
returns table(rank bigint, user_id uuid, nick text, emblem text, avatar_v int, stars int, gold_earned bigint, accuracy numeric, wins int, battles int, ach int)
language sql stable security definer set search_path = public as $$
  with b as (
    select p.id, p.nick, p.emblem, p.avatar_v, public._total_stars(s) as stars, s.gold_earned,
      round(100.0 * coalesce((s.stats->>'correct')::numeric,0) / greatest(1, coalesce((s.stats->>'asked')::numeric,0)), 1) as accuracy,
      coalesce((s.stats->>'wins')::int,0) as wins, coalesce((s.stats->>'battles')::int,0) as battles,
      (select count(*)::int from public.achievements a where a.user_id = p.id) as ach,
      coalesce((s.stats->>'asked')::int,0) as asked
    from public.profiles p join public.state s on s.user_id = p.id
  ), r as (
    select *, row_number() over (order by
      case p_sort when 'gold' then gold_earned::numeric when 'accuracy' then case when asked >= 50 then accuracy else -1 end
                  when 'ach' then ach::numeric else stars::numeric end desc, gold_earned desc, nick) as rk
    from b where battles > 0 or gold_earned > 0
  )
  select rk, id, nick, emblem, avatar_v, stars, gold_earned, accuracy, wins, battles, ach from r
  where rk <= greatest(1, least(p_limit, 200)) or id = auth.uid()
  order by rk
$$;

-- ---------- Panel admina ----------
create or replace function public._admin() returns void language plpgsql stable security definer set search_path = public as $$
begin
  if not exists(select 1 from public.profiles where id = auth.uid() and is_admin) then raise exception 'not_admin'; end if;
end $$;

create or replace function public.admin_players() returns table(id uuid, login text, nick text, created_at timestamptz, stars int, gold bigint, gold_earned bigint, battles int, last_battle timestamptz)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  perform public._admin();
  return query select p.id, p.login, p.nick, p.created_at, public._total_stars(s), s.gold, s.gold_earned, coalesce((s.stats->>'battles')::int,0),
    (select max(started_at) from public.battles bb where bb.user_id = p.id)
  from public.profiles p join public.state s on s.user_id = p.id order by p.created_at;
end $$;

create or replace function public.admin_reset_progress(p_user uuid) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  perform public._admin();
  delete from public.battles where user_id = p_user;
  delete from public.quizzes where user_id = p_user;
  delete from public.achievements where user_id = p_user;
  update public.state set gold = 0, gold_earned = 0, skins = '{}', equip = '{}', nauka = '{}', loot = '{"unl":1,"stars":{}}',
    endless_won = 0, stats = '{}', rev = rev + 1, updated_at = now() where user_id = p_user;
  return true;
end $$;

create or replace function public.admin_set_password(p_user uuid, p_password text) returns boolean
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform public._admin();
  if char_length(p_password) < 6 then raise exception 'weak_password'; end if;
  update auth.users set encrypted_password = crypt(p_password, gen_salt('bf')) where id = p_user;
  return found;
end $$;

-- ---------- Uprawnienia do funkcji ----------
revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function public.load_state(), public.start_battle(text,int,int), public.finish_battle(uuid,boolean,int,int,int,int,int,int,int),
  public.open_chest(uuid), public.start_quiz(text), public.finish_quiz(uuid,int,int,int), public.mark_read(text,int),
  public.finish_nied(text,int,int,int), public.buy_skin(text), public.set_equip(text,text), public.set_prefs(jsonb),
  public.set_profile(text,text), public.set_avatar(boolean), public.get_leaderboard(text,int), public.sandbox_get(), public.sandbox_set(jsonb),
  public.admin_players(), public.admin_reset_progress(uuid), public.admin_set_password(uuid,text) to authenticated;
grant execute on function public.get_leaderboard(text,int), public.login_taken(text) to anon, authenticated;
grant execute on function public.loot_gold(int), public.stars_for(numeric,numeric) to anon, authenticated;

-- ---------- Zdjęcia profilowe (Supabase Storage) ----------
do $$ begin
  if exists(select 1 from information_schema.schemata where schema_name = 'storage') then
    insert into storage.buckets(id, name, public) values ('avatars','avatars', true) on conflict (id) do update set public = true;
    execute 'drop policy if exists "avatars_read" on storage.objects';
    execute 'drop policy if exists "avatars_insert_own" on storage.objects';
    execute 'drop policy if exists "avatars_update_own" on storage.objects';
    execute 'drop policy if exists "avatars_delete_own" on storage.objects';
    execute $p$create policy "avatars_read" on storage.objects for select to anon, authenticated using (bucket_id = 'avatars')$p$;
    execute $p$create policy "avatars_insert_own" on storage.objects for insert to authenticated with check (bucket_id = 'avatars' and name = (select auth.uid())::text || '.jpg')$p$;
    execute $p$create policy "avatars_update_own" on storage.objects for update to authenticated using (bucket_id = 'avatars' and name = (select auth.uid())::text || '.jpg')$p$;
    execute $p$create policy "avatars_delete_own" on storage.objects for delete to authenticated using (bucket_id = 'avatars' and name = (select auth.uid())::text || '.jpg')$p$;
  end if;
exception when others then
  raise notice 'Zdjęcia profilowe: nie udało się ustawić Storage (%). Reszta gry działa.', sqlerrm;
end $$;
-- ---------- KATALOG (wygenerowany z gry) ----------
delete from public.cat_levels; delete from public.cat_nauka; delete from public.cat_quiz;
insert into public.cat_levels(campaign,idx,act,boss,final,n,foe,cells) values
('nauka:prawo/kol1',0,1,false,false,6,4,7),
('nauka:prawo/kol1',1,1,false,false,7,4,8),
('nauka:prawo/kol1',2,1,false,false,7,4,8),
('nauka:prawo/kol1',3,1,true,false,7,5,9),
('nauka:prawo/kol1',4,2,false,false,8,6,13),
('nauka:prawo/kol1',5,2,false,false,8,6,13),
('nauka:prawo/kol1',6,2,false,false,8,6,13),
('nauka:prawo/kol1',7,2,true,false,8,6,13),
('nauka:prawo/kol1',8,3,false,false,9,7,16),
('nauka:prawo/kol1',9,3,false,false,9,7,16),
('nauka:prawo/kol1',10,3,false,false,9,7,16),
('nauka:prawo/kol1',11,3,true,false,10,10,20),
('nauka:prawo/kol1',12,4,false,false,10,11,23),
('nauka:prawo/kol1',13,4,false,false,10,11,23),
('nauka:prawo/kol1',14,4,false,false,11,9,23),
('nauka:prawo/kol1',15,4,true,false,11,9,23),
('nauka:prawo/kol1',16,5,false,false,11,9,24),
('nauka:prawo/kol1',17,5,false,false,12,9,25),
('nauka:prawo/kol1',18,5,false,false,12,9,25),
('nauka:prawo/kol1',19,5,true,true,13,10,30),
('nauka:finanse/kol1',0,1,false,false,6,4,7),
('nauka:finanse/kol1',1,1,false,false,7,4,8),
('nauka:finanse/kol1',2,1,false,false,7,4,8),
('nauka:finanse/kol1',3,1,true,false,7,5,9),
('nauka:finanse/kol1',4,2,false,false,7,5,9),
('nauka:finanse/kol1',5,2,false,false,8,6,13),
('nauka:finanse/kol1',6,2,false,false,8,6,13),
('nauka:finanse/kol1',7,2,true,false,8,6,13),
('nauka:finanse/kol1',8,3,false,false,8,6,13),
('nauka:finanse/kol1',9,3,false,false,9,7,16),
('nauka:finanse/kol1',10,3,false,false,9,7,16),
('nauka:finanse/kol1',11,3,true,false,9,7,16),
('nauka:finanse/kol1',12,4,false,false,9,7,16),
('nauka:finanse/kol1',13,4,false,false,10,10,20),
('nauka:finanse/kol1',14,4,false,false,10,10,20),
('nauka:finanse/kol1',15,4,true,false,10,11,23),
('nauka:finanse/kol1',16,5,false,false,10,11,23),
('nauka:finanse/kol1',17,5,false,false,11,9,23),
('nauka:finanse/kol1',18,5,false,false,11,9,23),
('nauka:finanse/kol1',19,5,true,false,11,9,24),
('nauka:finanse/kol1',20,6,false,false,11,9,24),
('nauka:finanse/kol1',21,6,false,false,12,9,25),
('nauka:finanse/kol1',22,6,false,false,12,9,25),
('nauka:finanse/kol1',23,6,true,true,13,10,30),
('loot',0,1,false,false,6,4,7),
('loot',1,1,false,false,6,4,7),
('loot',2,1,false,false,7,4,8),
('loot',3,1,true,false,7,4,8),
('loot',4,2,false,false,7,4,8),
('loot',5,2,false,false,7,4,8),
('loot',6,2,false,false,7,5,9),
('loot',7,2,true,false,7,5,9),
('loot',8,3,false,false,7,5,9),
('loot',9,3,false,false,8,6,13),
('loot',10,3,false,false,8,6,13),
('loot',11,3,true,false,8,6,13),
('loot',12,4,false,false,8,6,13),
('loot',13,4,false,false,8,6,13),
('loot',14,4,false,false,8,6,13),
('loot',15,4,true,false,8,6,13),
('loot',16,5,false,false,8,6,13),
('loot',17,5,false,false,9,7,16),
('loot',18,5,false,false,9,7,16),
('loot',19,5,true,false,9,7,16),
('loot',20,6,false,false,9,7,16),
('loot',21,6,false,false,9,7,16),
('loot',22,6,false,false,9,7,16),
('loot',23,6,true,false,9,7,16),
('loot',24,7,false,false,10,10,20),
('loot',25,7,false,false,10,10,20),
('loot',26,7,false,false,10,10,20),
('loot',27,7,true,false,10,11,23),
('loot',28,8,false,false,10,11,23),
('loot',29,8,false,false,10,11,23),
('loot',30,8,false,false,10,11,23),
('loot',31,8,true,false,11,9,23),
('loot',32,9,false,false,11,9,23),
('loot',33,9,false,false,11,9,23),
('loot',34,9,false,false,11,9,23),
('loot',35,9,true,false,11,9,24),
('loot',36,10,false,false,11,9,24),
('loot',37,10,false,false,11,9,24),
('loot',38,10,false,false,12,9,25),
('loot',39,10,true,false,12,9,25),
('loot',40,11,false,false,12,9,25),
('loot',41,11,false,false,12,9,25),
('loot',42,11,false,false,13,10,30),
('loot',43,11,true,true,13,10,30);
insert into public.cat_nauka(campaign,subject,groups) values ('prawo/kol1','prawo',5),('finanse/kol1','finanse',6);
insert into public.cat_quiz(exam,n) values ('prawo/kol1',28),('finanse/kol1',129);
insert into public.cat_skins(id,rar,price,name) values ('smola','c',2500,'Smolny kadłub'),('krew','c',2500,'Krwawe żagle'),('kupiec','c',2500,'Kupiec z Lewantu'),('mech','c',2500,'Zarośnięty mchem'),('lod','r',8000,'Lodowy kliper'),('koral','r',8000,'Koralowa rafa'),('noc','r',8000,'Nocna straż'),('burza','r',8000,'Burzowy'),('vasa','h',20000,'Vasa (1628)'),('sovereign','h',20000,'Sovereign of the Seas (1637)'),('hind','h',20000,'Golden Hind (1577)'),('trinidad','h',20000,'Santísima Trinidad'),('maryrose','h',20000,'Mary Rose (1511)'),('zloty','l',60000,'Złoty galeon'),('widmo','l',60000,'Okręt widmo'),('otchlan','l',60000,'Z otchłani'),('ogien','l',60000,'Ognisty'),('kosc','l',60000,'Kościany'),('r_loot','q',0,'Okręt Króla Piratów'),('r_prawo','q',0,'Okręt Kodeksu'),('r_finanse','q',0,'Galeon Kompanii Wschodnioindyjskiej'),('opal','m',150000,'Opalizujący Król Mórz')
 on conflict (id) do update set rar=excluded.rar, price=excluded.price, name=excluded.name;
insert into public.cat_ach(key,name,info,ord) values ('first_blood','Pierwsza krew','Wygraj pierwszą bitwę',0),('wins10','Kapitan','Wygraj 10 bitew',1),('wins50','Admirał','Wygraj 50 bitew',2),('sunk100','Postrach mórz','Zatop 100 okrętów wroga',3),('flawless','Bez draśnięcia','Wygraj bitwę bez straty statku',4),('streak10','Seria dziesięciu','10 dobrych odpowiedzi z rzędu w bitwie',5),('golden10','Złota rączka','Odpowiedz na 10 złotych pytań',6),('correct250','Pilny uczeń','250 poprawnych odpowiedzi',7),('correct1000','Kujon','1000 poprawnych odpowiedzi',8),('stars3x10','Perfekcjonista','10 poziomów na 3★',9),('loot_done','Król Piratów','Ukończ całe Łupienie',10),('endless5','Łowca eskadr','Pokonaj 5 eskadr bez końca',11),('endless20','Niezatapialny','Pokonaj 20 eskadr bez końca',12),('skins5','Kolekcjoner','Zdobądź 5 skinów',13),('skin_hist','Skarb historii','Zdobądź skin historyczny',14),('quiz10','Mól książkowy','Ukończ 10 quizów',15),('rich','Bogacz','Zarób łącznie 5000 dublonów',16),('sniper','Snajper','Celność ≥90% przy min. 200 pytaniach',17),('nauka:prawo','Mistrz: Prawo','Ukończ całą Naukę: Prawo',18),('nauka:finanse','Mistrz: Finanse','Ukończ całą Naukę: Finanse',19)
 on conflict (key) do update set name=excluded.name, info=excluded.info, ord=excluded.ord;
