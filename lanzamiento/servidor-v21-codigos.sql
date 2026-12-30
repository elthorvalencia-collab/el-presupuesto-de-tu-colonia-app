-- =====================================================================
-- EL PRESUPUESTO DE TU COLONIA — Códigos de regalo v2.1
-- © 2026 Héctor Valencia
-- ---------------------------------------------------------------------
-- DÓNDE: proyecto Supabase COMPARTIDO existente «consentidogs».
-- Crea SOLO objetos presupuesto_codigos* y actualiza la función
-- presupuesto_perfil_proteger_plan para permitir el canje seguro.
-- No toca tablas de ConsentiDogs, Pollos EL CORDERO ni otros proyectos.
-- Re-ejecutable sin borrar códigos ni canjes existentes.
--
-- Seguridad:
-- * El código completo NO se guarda: solo su hash SHA-256.
-- * Generar/listar/apagar: solo cuenta marcada dueño + PIN de dueño.
-- * Canjear: invitado o cuenta; el servidor cuenta usos con candado,
--   un mismo celular/cuenta no consume dos usos del mismo código.
-- * Sin datos sensibles: nota corta del dueño, sin teléfonos ni CURP.
-- =====================================================================

create extension if not exists pgcrypto;

create table if not exists public.presupuesto_codigos_regalo (
  id            uuid primary key default gen_random_uuid(),
  codigo_hash   text not null unique check (char_length(codigo_hash) = 64),
  plan          text not null check (plan in ('comite','escuela','negocio')),
  duracion_dias integer check (duracion_dias is null or duracion_dias in (30,180,365)),
  usos_max      integer not null default 1 check (usos_max between 1 and 500),
  usos_hechos   integer not null default 0 check (usos_hechos >= 0),
  activo        boolean not null default true,
  nota          text not null default '' check (char_length(nota) <= 80),
  vence_en      timestamptz,
  creado_por    uuid references auth.users(id) on delete set null,
  creado_en     timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  check (usos_hechos <= usos_max)
);

create table if not exists public.presupuesto_codigos_canjes (
  id               uuid primary key default gen_random_uuid(),
  codigo_id        uuid not null references public.presupuesto_codigos_regalo(id) on delete cascade,
  usuario_id       uuid references auth.users(id) on delete set null,
  dispositivo_hash text not null check (char_length(dispositivo_hash) between 16 and 128),
  plan             text not null check (plan in ('comite','escuela','negocio')),
  plan_hasta       timestamptz,
  canjeado_en      timestamptz not null default now(),
  unique (codigo_id, dispositivo_hash)
);
create unique index if not exists presupuesto_codigos_canjes_usuario_unico
  on public.presupuesto_codigos_canjes (codigo_id, usuario_id)
  where usuario_id is not null;

create table if not exists public.presupuesto_codigos_intentos (
  dispositivo_hash text primary key check (char_length(dispositivo_hash) between 16 and 128),
  intentos         integer not null default 0,
  ventana_inicio   timestamptz not null default now()
);

alter table public.presupuesto_codigos_regalo   enable row level security;
alter table public.presupuesto_codigos_canjes   enable row level security;
alter table public.presupuesto_codigos_intentos enable row level security;
-- Sin políticas: nadie lee/escribe estas tablas directo desde la app.
revoke all on public.presupuesto_codigos_regalo   from anon, authenticated;
revoke all on public.presupuesto_codigos_canjes   from anon, authenticated;
revoke all on public.presupuesto_codigos_intentos from anon, authenticated;

-- El canje seguro marca una bandera local de transacción para poder
-- subir el plan del perfil; cualquier otro intento sigue bloqueado.
create or replace function public.presupuesto_perfil_proteger_plan()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if (new.plan is distinct from old.plan or new.plan_hasta is distinct from old.plan_hasta)
     and not public.presupuesto_es_dueno()
     and coalesce(current_setting('presupuesto.canje_regalo', true), '') <> '1' then
    raise exception 'El plan solo lo cambia el dueño.';
  end if;
  return new;
end $$;

create or replace function public.presupuesto_codigo_normalizar(p_codigo text)
returns text language sql immutable set search_path = public as $$
  select upper(regexp_replace(coalesce(p_codigo,''), '[^A-Za-z0-9]', '', 'g'))
$$;

create or replace function public.presupuesto_generar_codigo_regalo(
  p_plan text, p_duracion_dias integer, p_usos integer, p_nota text, p_pin text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_alfabeto constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  v_codigo text; v_crudo text := ''; v_id uuid; i integer; v_bytes bytea;
begin
  if not public.presupuesto_es_dueno() then
    return jsonb_build_object('ok', false, 'estado', 'no_dueno');
  end if;
  if not public.presupuesto_verificar_pin_dueno(coalesce(p_pin,'')) then
    return jsonb_build_object('ok', false, 'estado', 'pin_incorrecto');
  end if;
  if p_plan not in ('comite','escuela','negocio') then
    return jsonb_build_object('ok', false, 'estado', 'plan_invalido');
  end if;
  if p_duracion_dias is not null and p_duracion_dias not in (30,180,365) then
    return jsonb_build_object('ok', false, 'estado', 'duracion_invalida');
  end if;
  if coalesce(p_usos,0) < 1 or p_usos > 500 then
    return jsonb_build_object('ok', false, 'estado', 'usos_invalidos');
  end if;
  loop
    v_crudo := '';
    v_bytes := gen_random_bytes(8);
    for i in 1..8 loop
      v_crudo := v_crudo || substr(v_alfabeto, 1 + (get_byte(v_bytes, i-1) % 31), 1);
    end loop;
    v_codigo := 'HV-' || substr(v_crudo,1,4) || '-' || substr(v_crudo,5,4);
    begin
      insert into public.presupuesto_codigos_regalo
        (codigo_hash, plan, duracion_dias, usos_max, nota, vence_en, creado_por)
      values
        (encode(digest(public.presupuesto_codigo_normalizar(v_codigo), 'sha256'), 'hex'),
         p_plan, p_duracion_dias, p_usos, left(coalesce(p_nota,''), 80),
         case when p_duracion_dias is null then null
              else now() + make_interval(days => p_duracion_dias) end,
         auth.uid())
      returning id into v_id;
      exit;
    exception when unique_violation then
      -- colisión rarísima: genera otro
    end;
  end loop;
  insert into public.presupuesto_auditoria (actor_id, accion, entidad, entidad_id, detalle)
  values (auth.uid(), 'codigo_regalo_generado', 'presupuesto_codigos_regalo', v_id,
          jsonb_build_object('plan', p_plan, 'duracion_dias', p_duracion_dias, 'usos', p_usos));
  return jsonb_build_object('ok', true, 'estado', 'creado', 'id', v_id,
    'codigo', v_codigo, 'plan', p_plan, 'duracion_dias', p_duracion_dias,
    'usos_max', p_usos, 'nota', left(coalesce(p_nota,''),80));
end $$;

create or replace function public.presupuesto_listar_codigos_regalo(p_pin text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_lista jsonb;
begin
  if not public.presupuesto_es_dueno() then
    return jsonb_build_object('ok', false, 'estado', 'no_dueno');
  end if;
  if not public.presupuesto_verificar_pin_dueno(coalesce(p_pin,'')) then
    return jsonb_build_object('ok', false, 'estado', 'pin_incorrecto');
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', id, 'plan', plan, 'duracion_dias', duracion_dias,
      'usos_max', usos_max, 'usos_hechos', usos_hechos, 'activo', activo,
      'nota', nota, 'vence_en', vence_en, 'creado_en', creado_en)
    order by creado_en desc), '[]'::jsonb)
  into v_lista
  from (select * from public.presupuesto_codigos_regalo order by creado_en desc limit 200) c;
  return jsonb_build_object('ok', true, 'codigos', v_lista);
end $$;

create or replace function public.presupuesto_apagar_codigo_regalo(
  p_id uuid, p_activo boolean, p_pin text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.presupuesto_es_dueno() then
    return jsonb_build_object('ok', false, 'estado', 'no_dueno');
  end if;
  if not public.presupuesto_verificar_pin_dueno(coalesce(p_pin,'')) then
    return jsonb_build_object('ok', false, 'estado', 'pin_incorrecto');
  end if;
  update public.presupuesto_codigos_regalo
     set activo = coalesce(p_activo,false), actualizado_en = now()
   where id = p_id;
  if not found then
    return jsonb_build_object('ok', false, 'estado', 'no_existe');
  end if;
  insert into public.presupuesto_auditoria (actor_id, accion, entidad, entidad_id, detalle)
  values (auth.uid(), case when p_activo then 'codigo_regalo_encendido' else 'codigo_regalo_apagado' end,
          'presupuesto_codigos_regalo', p_id, '{}'::jsonb);
  return jsonb_build_object('ok', true, 'id', p_id, 'activo', coalesce(p_activo,false));
end $$;

create or replace function public.presupuesto_canjear_codigo_regalo(
  p_codigo text, p_dispositivo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_disp text := left(coalesce(p_dispositivo,''), 128);
  v_norm text := public.presupuesto_codigo_normalizar(p_codigo);
  v_hash text;
  c public.presupuesto_codigos_regalo%rowtype;
  v_previo public.presupuesto_codigos_canjes%rowtype;
  v_hasta timestamptz;
  v_intentos integer;
begin
  if char_length(v_disp) < 16 then
    return jsonb_build_object('ok', false, 'estado', 'dispositivo_invalido');
  end if;
  -- freno anti-adivinanza: 20 fallos por hora y celular
  insert into public.presupuesto_codigos_intentos (dispositivo_hash, intentos, ventana_inicio)
  values (v_disp, 0, now())
  on conflict (dispositivo_hash) do update
    set intentos = case when public.presupuesto_codigos_intentos.ventana_inicio < now() - interval '1 hour'
                        then 0 else public.presupuesto_codigos_intentos.intentos end,
        ventana_inicio = case when public.presupuesto_codigos_intentos.ventana_inicio < now() - interval '1 hour'
                        then now() else public.presupuesto_codigos_intentos.ventana_inicio end
  returning intentos into v_intentos;
  if v_intentos >= 20 then
    return jsonb_build_object('ok', false, 'estado', 'demasiados_intentos');
  end if;

  if char_length(v_norm) <> 10 or left(v_norm,2) <> 'HV' then
    update public.presupuesto_codigos_intentos set intentos = intentos + 1
     where dispositivo_hash = v_disp;
    return jsonb_build_object('ok', false, 'estado', 'invalido');
  end if;
  v_hash := encode(digest(v_norm, 'sha256'), 'hex');

  select * into c from public.presupuesto_codigos_regalo
   where codigo_hash = v_hash for update;
  if not found then
    update public.presupuesto_codigos_intentos set intentos = intentos + 1
     where dispositivo_hash = v_disp;
    return jsonb_build_object('ok', false, 'estado', 'invalido');
  end if;

  -- mismo celular o misma cuenta: no consume otro uso, devuelve su pase
  select * into v_previo from public.presupuesto_codigos_canjes
   where codigo_id = c.id
     and (dispositivo_hash = v_disp or (auth.uid() is not null and usuario_id = auth.uid()))
   limit 1;
  if found then
    return jsonb_build_object('ok', true, 'estado', 'ya_canjeado',
      'plan', v_previo.plan, 'plan_hasta', v_previo.plan_hasta,
      'duracion_dias', c.duracion_dias);
  end if;

  if not c.activo then
    return jsonb_build_object('ok', false, 'estado', 'apagado');
  end if;
  if c.vence_en is not null and c.vence_en < now() then
    return jsonb_build_object('ok', false, 'estado', 'vencido');
  end if;
  if c.usos_hechos >= c.usos_max then
    return jsonb_build_object('ok', false, 'estado', 'agotado');
  end if;

  v_hasta := case when c.duracion_dias is null then null
                  else now() + make_interval(days => c.duracion_dias) end;
  insert into public.presupuesto_codigos_canjes
    (codigo_id, usuario_id, dispositivo_hash, plan, plan_hasta)
  values (c.id, auth.uid(), v_disp, c.plan, v_hasta);
  update public.presupuesto_codigos_regalo
     set usos_hechos = usos_hechos + 1, actualizado_en = now()
   where id = c.id;

  if auth.uid() is not null then
    perform set_config('presupuesto.canje_regalo', '1', true);
    update public.presupuesto_perfiles
       set plan = c.plan, plan_hasta = v_hasta, actualizado_en = now()
     where id = auth.uid();
    perform set_config('presupuesto.canje_regalo', '', true);
  end if;

  return jsonb_build_object('ok', true, 'estado', 'canjeado',
    'plan', c.plan, 'plan_hasta', v_hasta, 'duracion_dias', c.duracion_dias);
end $$;

revoke all on function public.presupuesto_generar_codigo_regalo(text,integer,integer,text,text) from public, anon;
revoke all on function public.presupuesto_listar_codigos_regalo(text) from public, anon;
revoke all on function public.presupuesto_apagar_codigo_regalo(uuid,boolean,text) from public, anon;
revoke all on function public.presupuesto_canjear_codigo_regalo(text,text) from public;
grant execute on function public.presupuesto_generar_codigo_regalo(text,integer,integer,text,text) to authenticated;
grant execute on function public.presupuesto_listar_codigos_regalo(text) to authenticated;
grant execute on function public.presupuesto_apagar_codigo_regalo(uuid,boolean,text) to authenticated;
grant execute on function public.presupuesto_canjear_codigo_regalo(text,text) to anon, authenticated;
