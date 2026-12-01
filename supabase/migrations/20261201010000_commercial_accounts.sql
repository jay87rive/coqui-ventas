alter table public.profiles
  add column account_type text not null default 'personal'
    check (account_type in ('personal', 'business'));

create function private.enforce_marketplace_account_limit()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  seller_type text;
  sensitive_categories constant uuid[] := array[
    '11ba5e55-798e-405d-abdc-5bdf1ae3cd97'::uuid,
    '15428c40-3947-4709-bab4-290a86daa9d2'::uuid
  ];
  active_count integer;
begin
  if new.status not in ('available', 'pending') then
    return new;
  end if;

  if tg_op = 'UPDATE' then
    if old.status in ('available', 'pending')
       and old.category_id = new.category_id
       and old.seller_id = new.seller_id then
      return new;
    end if;
  end if;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(new.seller_id::text, 0));
  select p.account_type into strict seller_type
  from public.profiles p where p.id = new.seller_id;

  if seller_type = 'personal' and not (new.category_id = any(sensitive_categories)) then
    return new;
  end if;

  select count(*) into active_count
  from public.listings l
  where l.seller_id = new.seller_id and l.id <> new.id
    and l.status in ('available', 'pending')
    and (seller_type = 'business' or l.category_id = any(sensitive_categories));

  if seller_type = 'business' and active_count >= 4 then
    raise exception 'Alcanzaste el límite de 4 anuncios activos de Comercial Gratis. Pausa uno antes de publicar otro.';
  elsif seller_type = 'personal' and active_count >= 3 then
    raise exception 'Alcanzaste el límite personal de 3 anuncios activos en Vehículos y Alquiler. Convierte tu cuenta a Comercial desde Mi Coquí.';
  end if;
  return new;
end;
$$;

revoke all on function private.enforce_marketplace_account_limit() from public, anon, authenticated;
create trigger listings_enforce_marketplace_account_limit
before insert or update of status, category_id, seller_id on public.listings
for each row execute function private.enforce_marketplace_account_limit();

create function private.prevent_marketplace_account_downgrade()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if old.account_type = 'business' and new.account_type = 'personal'
     and auth.uid() is not null then
    raise exception 'Contacta a Coqui Ventas para cambiar tu cuenta Comercial a Personal.';
  end if;
  return new;
end;
$$;

create trigger profiles_prevent_marketplace_account_downgrade
before update of account_type on public.profiles
for each row execute function private.prevent_marketplace_account_downgrade();

create or replace function private.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id, display_name, account_type)
  values (
    new.id,
    nullif(trim(coalesce(new.raw_user_meta_data ->> 'display_name', new.raw_user_meta_data ->> 'full_name', '')), ''),
    case when new.raw_user_meta_data ->> 'account_type' = 'business' then 'business' else 'personal' end
  )
  on conflict (id) do nothing;
  return new;
end;
$$;
