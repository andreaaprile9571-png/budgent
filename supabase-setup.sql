-- =====================================================================
-- BUDGENT FAMILY - configurazione del database Supabase
-- Incolla tutto in Supabase > SQL Editor > New query > Run.
-- Si puo' rieseguire: non cancella i dati esistenti.
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------- Tabelle ----------
create table if not exists public.families (
  id          uuid primary key default gen_random_uuid(),
  name        text not null check (char_length(name) between 1 and 60),
  invite_code text not null unique default upper(substr(encode(gen_random_bytes(5), 'hex'), 1, 8)),
  created_by  uuid not null default auth.uid() references auth.users(id) on delete cascade,
  created_at  timestamptz not null default now()
);

create table if not exists public.family_members (
  family_id    uuid not null references public.families(id) on delete cascade,
  user_id      uuid not null references auth.users(id) on delete cascade,
  display_name text not null check (char_length(display_name) between 1 and 40),
  joined_at    timestamptz not null default now(),
  primary key (family_id, user_id)
);

-- Stipendio di ciascun membro, mese per mese ('YYYY-MM')
create table if not exists public.family_incomes (
  family_id uuid not null references public.families(id) on delete cascade,
  user_id   uuid not null references auth.users(id) on delete cascade,
  ym        text not null check (ym ~ '^\d{4}-\d{2}$'),
  salary    numeric(12,2) not null default 0 check (salary >= 0),
  other     numeric(12,2) not null default 0 check (other >= 0),
  updated_at timestamptz not null default now(),
  primary key (family_id, user_id, ym)
);

-- Spese: kind = 'shared' (divisa, quote in split) oppure 'personal' (di owner)
create table if not exists public.family_expenses (
  id         uuid primary key default gen_random_uuid(),
  family_id  uuid not null references public.families(id) on delete cascade,
  name       text not null check (char_length(name) between 1 and 120),
  amount     numeric(12,2) not null check (amount > 0),
  cat        text not null,
  date       date not null,
  kind       text not null check (kind in ('shared','personal')),
  paid_by    uuid not null references auth.users(id) on delete cascade,
  owner      uuid references auth.users(id) on delete cascade,
  split      jsonb not null default '{}'::jsonb,   -- { "<user_id>": percentuale, ... }
  created_by uuid not null default auth.uid() references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (kind = 'shared' or owner is not null)
);
create index if not exists family_expenses_family_date on public.family_expenses (family_id, date);

-- Spese fisse ricorrenti (mutuo, bollette, abbonamenti...)
create table if not exists public.family_fixed (
  id         uuid primary key default gen_random_uuid(),
  family_id  uuid not null references public.families(id) on delete cascade,
  name       text not null check (char_length(name) between 1 and 120),
  amount     numeric(12,2) not null check (amount > 0),
  period     text not null default 'mese',
  months     integer,  -- solo per period = 'rate': numero di rate mensili
  cat        text not null,
  from_ym    text not null check (from_ym ~ '^\d{4}-\d{2}$'),
  kind       text not null check (kind in ('shared','personal')),
  paid_by    uuid not null references auth.users(id) on delete cascade,
  owner      uuid references auth.users(id) on delete cascade,
  split      jsonb not null default '{}'::jsonb,
  created_by uuid not null default auth.uid() references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  check (kind = 'shared' or owner is not null)
);

-- Pagamenti a rate (aggiunto dopo: valido anche su database gia' creati)
alter table public.family_fixed add column if not exists months integer;
alter table public.family_fixed drop constraint if exists family_fixed_period_check;
alter table public.family_fixed add constraint family_fixed_period_check check (period in ('mese','anno','rate'));
alter table public.family_fixed drop constraint if exists family_fixed_months_check;
alter table public.family_fixed add constraint family_fixed_months_check check (
  (period = 'rate' and months between 2 and 120) or (period <> 'rate' and months is null));

-- Rimborsi tra membri (come "Salda" su Splitwise)
create table if not exists public.family_settlements (
  id         uuid primary key default gen_random_uuid(),
  family_id  uuid not null references public.families(id) on delete cascade,
  from_user  uuid not null references auth.users(id) on delete cascade,
  to_user    uuid not null references auth.users(id) on delete cascade,
  amount     numeric(12,2) not null check (amount > 0),
  date       date not null default current_date,
  note       text,
  created_by uuid not null default auth.uid() references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  check (from_user <> to_user)
);

-- ---------- Funzioni ----------
create or replace function public.is_family_member(f uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.family_members where family_id = f and user_id = auth.uid());
$$;

create or replace function public.both_members(f uuid, a uuid, b uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select (select count(*) from public.family_members where family_id = f and user_id in (a, coalesce(b, a))) = case when b is null or b = a then 1 else 2 end;
$$;

create or replace function public.create_family(p_name text, p_display text)
returns public.families language plpgsql security definer set search_path = public as $$
declare fam public.families;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  insert into public.families (name, created_by) values (trim(p_name), auth.uid()) returning * into fam;
  insert into public.family_members (family_id, user_id, display_name) values (fam.id, auth.uid(), trim(p_display));
  return fam;
end $$;

create or replace function public.join_family(p_code text, p_display text)
returns uuid language plpgsql security definer set search_path = public as $$
declare fid uuid; n int;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  select id into fid from public.families where invite_code = upper(trim(p_code));
  if fid is null then raise exception 'invalid_code'; end if;
  select count(*) into n from public.family_members where family_id = fid and user_id <> auth.uid();
  if n >= 6 then raise exception 'family_full'; end if;
  insert into public.family_members (family_id, user_id, display_name)
  values (fid, auth.uid(), trim(p_display))
  on conflict (family_id, user_id) do update set display_name = excluded.display_name;
  return fid;
end $$;

revoke all on function public.create_family(text, text) from public, anon;
revoke all on function public.join_family(text, text) from public, anon;
grant execute on function public.create_family(text, text) to authenticated;
grant execute on function public.join_family(text, text) to authenticated;
revoke all on function public.is_family_member(uuid) from public, anon;
revoke all on function public.both_members(uuid, uuid, uuid) from public, anon;
grant execute on function public.is_family_member(uuid) to authenticated;
grant execute on function public.both_members(uuid, uuid, uuid) to authenticated;

-- ---------- Sicurezza (Row Level Security) ----------
alter table public.families           enable row level security;
alter table public.family_members     enable row level security;
alter table public.family_incomes     enable row level security;
alter table public.family_expenses    enable row level security;
alter table public.family_fixed       enable row level security;
alter table public.family_settlements enable row level security;

do $$
declare t text;
begin
  -- elimina le policy precedenti di Budgent per poterle ricreare
  for t in select policyname || ' on public.' || tablename from pg_policies
           where schemaname = 'public' and policyname like 'budgent_%' loop
    execute 'drop policy ' || t;
  end loop;
end $$;

-- famiglie: le vede e modifica solo chi ne fa parte
create policy budgent_families_select on public.families for select to authenticated
  using (public.is_family_member(id));
create policy budgent_families_update on public.families for update to authenticated
  using (public.is_family_member(id)) with check (public.is_family_member(id));
create policy budgent_families_delete on public.families for delete to authenticated
  using (created_by = auth.uid());

-- membri: visibili ai membri; ognuno cambia il proprio nome o esce
create policy budgent_members_select on public.family_members for select to authenticated
  using (public.is_family_member(family_id));
create policy budgent_members_update on public.family_members for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy budgent_members_delete on public.family_members for delete to authenticated
  using (user_id = auth.uid());

-- stipendi: tutti i membri li vedono, ciascuno scrive solo il proprio
create policy budgent_incomes_select on public.family_incomes for select to authenticated
  using (public.is_family_member(family_id));
create policy budgent_incomes_insert on public.family_incomes for insert to authenticated
  with check (user_id = auth.uid() and public.is_family_member(family_id));
create policy budgent_incomes_update on public.family_incomes for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid() and public.is_family_member(family_id));
create policy budgent_incomes_delete on public.family_incomes for delete to authenticated
  using (user_id = auth.uid());

-- spese, spese fisse e rimborsi: tutti i membri leggono e scrivono,
-- e le persone indicate devono far parte della famiglia
create policy budgent_exp_select on public.family_expenses for select to authenticated
  using (public.is_family_member(family_id));
create policy budgent_exp_insert on public.family_expenses for insert to authenticated
  with check (public.is_family_member(family_id) and created_by = auth.uid() and public.both_members(family_id, paid_by, owner));
create policy budgent_exp_update on public.family_expenses for update to authenticated
  using (public.is_family_member(family_id)) with check (public.is_family_member(family_id) and public.both_members(family_id, paid_by, owner));
create policy budgent_exp_delete on public.family_expenses for delete to authenticated
  using (public.is_family_member(family_id));

create policy budgent_fixed_select on public.family_fixed for select to authenticated
  using (public.is_family_member(family_id));
create policy budgent_fixed_insert on public.family_fixed for insert to authenticated
  with check (public.is_family_member(family_id) and created_by = auth.uid() and public.both_members(family_id, paid_by, owner));
create policy budgent_fixed_update on public.family_fixed for update to authenticated
  using (public.is_family_member(family_id)) with check (public.is_family_member(family_id) and public.both_members(family_id, paid_by, owner));
create policy budgent_fixed_delete on public.family_fixed for delete to authenticated
  using (public.is_family_member(family_id));

create policy budgent_set_select on public.family_settlements for select to authenticated
  using (public.is_family_member(family_id));
create policy budgent_set_insert on public.family_settlements for insert to authenticated
  with check (public.is_family_member(family_id) and created_by = auth.uid() and public.both_members(family_id, from_user, to_user));
create policy budgent_set_delete on public.family_settlements for delete to authenticated
  using (public.is_family_member(family_id));

grant select, insert, update, delete on public.families, public.family_members, public.family_incomes,
  public.family_expenses, public.family_fixed, public.family_settlements to authenticated;

-- ---------- Aggiornamenti in tempo reale ----------
do $$
declare t text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach t in array array['family_members','family_incomes','family_expenses','family_fixed','family_settlements'] loop
      if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
        execute format('alter publication supabase_realtime add table public.%I', t);
      end if;
    end loop;
  end if;
end $$;
