-- =====================================================================
-- EL PRESUPUESTO DE TU COLONIA — Servidor v2.0 (LISTO PARA EJECUTAR)
-- © 2026 Héctor Valencia
-- ---------------------------------------------------------------------
-- DÓNDE: proyecto Supabase COMPARTIDO existente «consentidogs»
--        (SQL Editor del panel). Crea SOLO tablas presupuesto_*.
--        No toca taller_*, familia_*, robots_*, espejo_* ni gemelo_*.
-- CUÁNDO: solo cuando Héctor apruebe activar el servidor.
-- COSTO: $0 en plan Free (ver límites en que-sigue.md, Plan servidor v2.0).
--
-- PRIVACIDAD DURA (por diseño, no por promesa):
--   * No hay columnas para CURP, RFC, tarjetas, teléfonos, domicilios
--     exactos, rostros ni placas. Un filtro automático rechaza textos
--     que parezcan CURP/RFC/tarjeta/teléfono/correo/placa.
--   * DENUNCIAS: NO existe tabla de denuncias. Siguen privadas/locales
--     en el celular y por canales oficiales (911/089 y los de la app).
--     Nada de acusaciones públicas ni nombres sin prueba.
--   * Fotos: NO se crea bucket en v2.0 (evita rostros/placas y gasto
--     de almacenamiento). Fase posterior, con moderación previa.
--   * PIN de dueño: este archivo NO crea ningún PIN. Lo crea Héctor
--     desde la app después de que su cuenta quede marcada como dueño
--     (paso manual al final de este archivo). Nunca por chat.
--   * La llave secreta (service_role) NUNCA va en la app. La app solo
--     usa la llave pública (anon/publishable) + RLS de abajo.
--
-- Es re-ejecutable: si se corre dos veces, no duplica tablas ni datos.
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------------
-- 1) TABLAS
-- ---------------------------------------------------------------------

-- Perfiles: datos mínimos. El apodo es público solo si publica en el muro.
create table if not exists public.presupuesto_perfiles (
  id            uuid primary key references auth.users(id) on delete cascade,
  apodo         text not null check (char_length(apodo) between 2 and 40),
  tipo_cuenta   text not null default 'vecino'
                check (tipo_cuenta in ('vecino','comite','escuela','negocio')),
  colonia_id    uuid,
  plan          text not null default 'gratis'
                check (plan in ('gratis','comite','escuela','negocio')),
  plan_hasta    timestamptz,
  acepta_reglas boolean not null default false,
  creado_en     timestamptz not null default now(),
  actualizado_en timestamptz not null default now()
);

-- Roles internos (dueño/moderador). Solo el dueño los asigna.
-- Separados del perfil para que nadie se suba el rol editando su perfil.
create table if not exists public.presupuesto_roles (
  usuario_id uuid primary key references auth.users(id) on delete cascade,
  rol        text not null check (rol in ('dueno','moderador')),
  activo     boolean not null default true,
  creado_en  timestamptz not null default now()
);

-- Colonias: las propone un vecino (pendiente) y las verifica moderación.
create table if not exists public.presupuesto_colonias (
  id             uuid primary key default gen_random_uuid(),
  entidad        text not null check (char_length(entidad) between 2 and 60),
  municipio      text not null check (char_length(municipio) between 2 and 80),
  nombre         text not null check (char_length(nombre) between 2 and 80),
  clave_inegi    text check (clave_inegi is null or clave_inegi ~ '^[0-9]{2,12}$'),
  estado         text not null default 'pendiente'
                 check (estado in ('pendiente','verificada','rechazada')),
  creada_por     uuid references auth.users(id) on delete set null,
  revisada_por   uuid references auth.users(id) on delete set null,
  revisada_en    timestamptz,
  creado_en      timestamptz not null default now(),
  actualizado_en timestamptz not null default now()
);
create unique index if not exists presupuesto_colonias_unica
  on public.presupuesto_colonias (lower(entidad), lower(municipio), lower(nombre));

alter table public.presupuesto_perfiles
  drop constraint if exists presupuesto_perfiles_colonia_fk;
alter table public.presupuesto_perfiles
  add constraint presupuesto_perfiles_colonia_fk
  foreign key (colonia_id) references public.presupuesto_colonias(id) on delete set null;

-- Obras: públicas SOLO aprobadas y con fuente. Sin fuente = no se aprueba.
create table if not exists public.presupuesto_obras (
  id              uuid primary key default gen_random_uuid(),
  colonia_id      uuid not null references public.presupuesto_colonias(id) on delete cascade,
  titulo          text not null check (char_length(titulo) between 4 and 140),
  descripcion     text check (descripcion is null or char_length(descripcion) <= 1000),
  nivel           text not null check (nivel in ('municipal','estatal','federal','por_confirmar')),
  monto_aprobado  numeric(16,2) check (monto_aprobado is null or monto_aprobado >= 0),
  monto_ejercido  numeric(16,2) check (monto_ejercido is null or monto_ejercido >= 0),
  avance_pct      smallint check (avance_pct is null or avance_pct between 0 and 100),
  estado_obra     text not null default 'por_confirmar'
                  check (estado_obra in ('anunciada','en_obra','terminada','detenida','por_confirmar')),
  fuente_nombre   text check (fuente_nombre is null or char_length(fuente_nombre) <= 140),
  fuente_url      text check (fuente_url is null or fuente_url ~ '^https://'),
  fecha_corte     date,
  estado_revision text not null default 'pendiente'
                  check (estado_revision in ('pendiente','aprobada','rechazada','oculta')),
  motivo_revision text check (motivo_revision is null or char_length(motivo_revision) <= 300),
  creada_por      uuid references auth.users(id) on delete set null,
  revisada_por    uuid references auth.users(id) on delete set null,
  revisada_en     timestamptz,
  client_uuid     uuid,
  creado_en       timestamptz not null default now(),
  actualizado_en  timestamptz not null default now(),
  check (estado_revision <> 'aprobada'
         or (fuente_url is not null and fuente_nombre is not null and fecha_corte is not null))
);
create unique index if not exists presupuesto_obras_client_uuid
  on public.presupuesto_obras (creada_por, client_uuid) where client_uuid is not null;
create index if not exists presupuesto_obras_colonia
  on public.presupuesto_obras (colonia_id, estado_revision);

-- Reportes vecinales (bache, alumbrado, agua…): PRIVADOS por persona.
-- Al público solo salen agregados con retraso y mínimo de reportes.
-- No son denuncias: no llevan nombres de acusados ni domicilios exactos.
create table if not exists public.presupuesto_reportes (
  id              uuid primary key default gen_random_uuid(),
  colonia_id      uuid not null references public.presupuesto_colonias(id) on delete cascade,
  tipo            text not null check (tipo in
                  ('bache','alumbrado','agua','drenaje','basura','parque','transporte','otro')),
  zona_general    text check (zona_general is null or char_length(zona_general) <= 80),
  descripcion     text check (descripcion is null or char_length(descripcion) <= 600),
  estado          text not null default 'recibido'
                  check (estado in ('recibido','en_revision','atendido','cerrado','descartado')),
  autor_id        uuid not null references auth.users(id) on delete cascade,
  client_uuid     uuid,
  creado_en       timestamptz not null default now(),
  actualizado_en  timestamptz not null default now()
);
create unique index if not exists presupuesto_reportes_client_uuid
  on public.presupuesto_reportes (autor_id, client_uuid) where client_uuid is not null;
create index if not exists presupuesto_reportes_colonia
  on public.presupuesto_reportes (colonia_id, tipo, creado_en);

-- Muro vecinal: nace SIEMPRE pendiente; solo se ve aprobado.
create table if not exists public.presupuesto_muro (
  id              uuid primary key default gen_random_uuid(),
  colonia_id      uuid not null references public.presupuesto_colonias(id) on delete cascade,
  autor_id        uuid not null references auth.users(id) on delete cascade,
  texto           text not null check (char_length(texto) between 3 and 600),
  estado          text not null default 'pendiente'
                  check (estado in ('pendiente','aprobado','rechazado','oculto')),
  motivo_revision text check (motivo_revision is null or char_length(motivo_revision) <= 300),
  revisada_por    uuid references auth.users(id) on delete set null,
  revisada_en     timestamptz,
  client_uuid     uuid,
  creado_en       timestamptz not null default now(),
  actualizado_en  timestamptz not null default now()
);
create unique index if not exists presupuesto_muro_client_uuid
  on public.presupuesto_muro (autor_id, client_uuid) where client_uuid is not null;
create index if not exists presupuesto_muro_colonia
  on public.presupuesto_muro (colonia_id, estado, creado_en desc);

-- Reportar una publicación del muro (botón «Reportar»).
create table if not exists public.presupuesto_muro_reportes (
  id             uuid primary key default gen_random_uuid(),
  publicacion_id uuid not null references public.presupuesto_muro(id) on delete cascade,
  reportante_id  uuid not null references auth.users(id) on delete cascade,
  motivo         text not null check (motivo in
                 ('datos_personales','acusacion_sin_prueba','ofensa','spam','otro')),
  estado         text not null default 'pendiente'
                 check (estado in ('pendiente','atendido','descartado')),
  creado_en      timestamptz not null default now(),
  unique (publicacion_id, reportante_id)
);

-- Voto de prioridades: 1 voto por prioridad, colonia y mes por persona.
-- Al público solo agregados con retraso (24 h) y mínimo de 5 votos.
create table if not exists public.presupuesto_votos_prioridades (
  id          uuid primary key default gen_random_uuid(),
  usuario_id  uuid not null references auth.users(id) on delete cascade,
  colonia_id  uuid not null references public.presupuesto_colonias(id) on delete cascade,
  prioridad   text not null check (prioridad in
              ('agua','drenaje','alumbrado','calles','parques','transporte',
               'seguridad_prevencion','salud','educacion','otro')),
  periodo     text not null check (periodo ~ '^[0-9]{4}-[0-9]{2}$'),
  client_uuid uuid,
  creado_en   timestamptz not null default now(),
  unique (usuario_id, colonia_id, periodo, prioridad)
);
create index if not exists presupuesto_votos_colonia
  on public.presupuesto_votos_prioridades (colonia_id, periodo, prioridad);

-- Promesas públicas: cargo/dependencia + fuente obligatoria para aprobar.
-- Sin fuente verificable quedan «por verificar» y no se publican como hecho.
create table if not exists public.presupuesto_promesas (
  id              uuid primary key default gen_random_uuid(),
  colonia_id      uuid references public.presupuesto_colonias(id) on delete set null,
  titulo          text not null check (char_length(titulo) between 4 and 160),
  dependencia     text check (dependencia is null or char_length(dependencia) <= 120),
  nivel           text not null default 'por_confirmar'
                  check (nivel in ('municipal','estatal','federal','por_confirmar')),
  fecha_promesa   date,
  fecha_limite    date,
  estado_cumplimiento text not null default 'por_verificar'
                  check (estado_cumplimiento in
                    ('por_verificar','en_curso','cumplida','vencida','cancelada')),
  fuente_nombre   text check (fuente_nombre is null or char_length(fuente_nombre) <= 140),
  fuente_url      text check (fuente_url is null or fuente_url ~ '^https://'),
  fecha_corte     date,
  estado_revision text not null default 'pendiente'
                  check (estado_revision in ('pendiente','aprobada','rechazada','oculta')),
  motivo_revision text check (motivo_revision is null or char_length(motivo_revision) <= 300),
  creada_por      uuid references auth.users(id) on delete set null,
  revisada_por    uuid references auth.users(id) on delete set null,
  revisada_en     timestamptz,
  client_uuid     uuid,
  creado_en       timestamptz not null default now(),
  actualizado_en  timestamptz not null default now(),
  check (estado_revision <> 'aprobada'
         or (fuente_url is not null and fuente_nombre is not null and fecha_corte is not null))
);
create unique index if not exists presupuesto_promesas_client_uuid
  on public.presupuesto_promesas (creada_por, client_uuid) where client_uuid is not null;

-- Solicitudes de transparencia con folio: PRIVADAS, solo su dueño las ve.
-- Ni moderación ni el dueño de la app las leen por RLS. El folio oficial
-- es del usuario; al público solo agregados sin folio y con retraso.
create table if not exists public.presupuesto_solicitudes_folio (
  id               uuid primary key default gen_random_uuid(),
  usuario_id       uuid not null references auth.users(id) on delete cascade,
  dependencia      text not null check (char_length(dependencia) between 2 and 140),
  tema             text not null check (char_length(tema) between 3 and 200),
  folio_oficial    text check (folio_oficial is null or char_length(folio_oficial) <= 60),
  fecha_envio      date,
  fecha_limite     date,
  estado           text not null default 'preparando'
                   check (estado in ('preparando','enviada','en_espera','respondida','vencida','cerrada')),
  respuesta_resumen text check (respuesta_resumen is null or char_length(respuesta_resumen) <= 1000),
  compartir_agregado boolean not null default false,
  client_uuid      uuid,
  creado_en        timestamptz not null default now(),
  actualizado_en   timestamptz not null default now()
);
create unique index if not exists presupuesto_solicitudes_client_uuid
  on public.presupuesto_solicitudes_folio (usuario_id, client_uuid) where client_uuid is not null;

-- Fuentes oficiales verificadas (catálogo público con fecha de revisión).
create table if not exists public.presupuesto_fuentes (
  id                uuid primary key default gen_random_uuid(),
  nombre            text not null check (char_length(nombre) between 2 and 160),
  url               text not null check (url ~ '^https://'),
  nivel             text not null check (nivel in ('municipal','estatal','federal')),
  entidad           text check (entidad is null or char_length(entidad) <= 60),
  municipio         text check (municipio is null or char_length(municipio) <= 80),
  estado            text not null default 'por_verificar'
                    check (estado in ('verificada','por_verificar','caida')),
  fecha_verificacion date,
  creado_en         timestamptz not null default now(),
  actualizado_en    timestamptz not null default now()
);

-- Planes y precios: SOLO el dueño los cambia. Gratis en prueba al inicio.
create table if not exists public.presupuesto_planes (
  clave        text primary key check (clave in ('gratis','comite','escuela','negocio')),
  nombre       text not null,
  precio_mxn   numeric(10,2) not null default 0 check (precio_mxn >= 0),
  periodo      text not null default 'mes' check (periodo in ('mes','anio','unico')),
  en_prueba    boolean not null default true,
  descripcion  text check (descripcion is null or char_length(descripcion) <= 400),
  actualizado_en timestamptz not null default now()
);
insert into public.presupuesto_planes (clave, nombre, precio_mxn, en_prueba, descripcion) values
  ('gratis',  'Vecino',           0,   true, 'Lo esencial gratis para vecinos, siempre.'),
  ('comite',  'Comité',           29,  true, 'Para comités vecinales. Gratis en prueba.'),
  ('escuela', 'Escuela',          49,  true, 'Para escuelas y clases. Gratis en prueba.'),
  ('negocio', 'Negocio transparente', 149, true, 'Para negocios locales. Gratis en prueba.')
on conflict (clave) do nothing;

-- Configuración general (interruptores del dueño). Lectura pública solo
-- de claves marcadas públicas; escritura solo dueño.
create table if not exists public.presupuesto_config (
  clave        text primary key,
  valor        jsonb not null,
  es_publica   boolean not null default false,
  actualizado_en timestamptz not null default now()
);
insert into public.presupuesto_config (clave, valor, es_publica) values
  ('muro_activo',            'true'::jsonb,  true),
  ('muro_moderacion_previa', 'true'::jsonb,  true),
  ('votos_activos',          'true'::jsonb,  true),
  ('pagos_activos',          'false'::jsonb, true),
  ('aviso_prueba',           '"Todo gratis en prueba. Sin cobros."'::jsonb, true)
on conflict (clave) do nothing;

-- Bloqueos de moderación (spam/abuso). Solo moderación los ve y crea.
create table if not exists public.presupuesto_bloqueos (
  id             uuid primary key default gen_random_uuid(),
  usuario_id     uuid not null references auth.users(id) on delete cascade,
  motivo         text not null check (char_length(motivo) between 3 and 300),
  bloqueado_hasta timestamptz,
  creado_por     uuid references auth.users(id) on delete set null,
  creado_en      timestamptz not null default now()
);
create index if not exists presupuesto_bloqueos_usuario
  on public.presupuesto_bloqueos (usuario_id, bloqueado_hasta);

-- Auditoría de moderación/dueño (sin datos sensibles en el detalle).
create table if not exists public.presupuesto_auditoria (
  id          bigint generated always as identity primary key,
  actor_id    uuid references auth.users(id) on delete set null,
  accion      text not null check (char_length(accion) between 2 and 80),
  entidad     text not null check (char_length(entidad) between 2 and 60),
  entidad_id  uuid,
  detalle     jsonb not null default '{}'::jsonb,
  creado_en   timestamptz not null default now()
);

-- PIN de dueño: SOLO el hash, nunca el PIN. Sin políticas RLS = nadie
-- lo lee/escribe desde la app; solo las funciones seguras de abajo.
-- Nace vacío (pin_hash null): lo crea Héctor, nadie más.
create table if not exists public.presupuesto_dueno_config (
  id            smallint primary key default 1 check (id = 1),
  pin_hash      text,
  pin_creado_en timestamptz,
  actualizado_en timestamptz not null default now()
);
insert into public.presupuesto_dueno_config (id) values (1)
on conflict (id) do nothing;

create table if not exists public.presupuesto_dueno_intentos (
  usuario_id     uuid primary key references auth.users(id) on delete cascade,
  intentos       smallint not null default 0,
  bloqueado_hasta timestamptz,
  actualizado_en timestamptz not null default now()
);

-- ---------------------------------------------------------------------
-- 2) FUNCIONES DE APOYO (candados)
-- ---------------------------------------------------------------------
create or replace function public.presupuesto_es_dueno()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.presupuesto_roles
                 where usuario_id = auth.uid() and rol = 'dueno' and activo);
$$;

create or replace function public.presupuesto_es_moderador()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.presupuesto_roles
                 where usuario_id = auth.uid() and rol in ('dueno','moderador') and activo);
$$;

create or replace function public.presupuesto_esta_bloqueado(p_usuario uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.presupuesto_bloqueos
                 where usuario_id = p_usuario
                   and (bloqueado_hasta is null or bloqueado_hasta > now()));
$$;

-- Filtro anti-datos-sensibles para textos públicos/privados de la app.
create or replace function public.presupuesto_texto_seguro(p_texto text)
returns boolean language sql immutable as $$
  select p_texto is null or (
    -- CURP
    p_texto !~* '[A-Z]{4}[0-9]{6}[HM][A-Z]{5}[0-9A-Z][0-9]'
    -- RFC persona física/moral
    and p_texto !~* '[A-Z&Ñ]{3,4}[0-9]{6}[0-9A-Z]{3}'
    -- correo
    and p_texto !~* '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'
    -- teléfono / tarjeta: 10+ dígitos seguidos (con espacios o guiones)
    and p_texto !~ '([0-9][ .-]?){9,}[0-9]'
    -- placa típica ABC-123-A / ABC1234
    and p_texto !~* '\m[A-Z]{3}[- ]?[0-9]{3,4}[- ]?[A-Z]?\M'
  );
$$;

create or replace function public.presupuesto_revisar_texto()
returns trigger language plpgsql as $$
declare v_texto text;
begin
  v_texto := coalesce(
    case when tg_table_name = 'presupuesto_muro' then new.texto end,
    case when tg_table_name = 'presupuesto_reportes' then new.descripcion end,
    case when tg_table_name = 'presupuesto_obras' then new.descripcion end,
    case when tg_table_name = 'presupuesto_promesas' then new.titulo end,
    '');
  if not public.presupuesto_texto_seguro(v_texto) then
    raise exception 'Texto rechazado: parece traer datos personales (teléfono, CURP, RFC, tarjeta, correo o placa). Quítalos y vuelve a intentar.';
  end if;
  return new;
end $$;

create or replace function public.presupuesto_tocar_actualizado()
returns trigger language plpgsql as $$
begin new.actualizado_en := now(); return new; end $$;

-- Anti-spam del muro: máximo 10 publicaciones por persona cada 24 h.
create or replace function public.presupuesto_muro_antispam()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if (select count(*) from public.presupuesto_muro
      where autor_id = new.autor_id and creado_en > now() - interval '24 hours') >= 10 then
    raise exception 'Límite diario del muro alcanzado. Intenta mañana.';
  end if;
  return new;
end $$;

-- Nadie se sube el plan solo: plan/plan_hasta solo los cambia el dueño
-- (o el sistema de pagos futuro con llave secreta, fuera de la app).
create or replace function public.presupuesto_perfil_proteger_plan()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if (new.plan is distinct from old.plan or new.plan_hasta is distinct from old.plan_hasta)
     and not public.presupuesto_es_dueno() then
    raise exception 'El plan solo lo cambia el dueño.';
  end if;
  return new;
end $$;

drop trigger if exists trg_presupuesto_muro_texto on public.presupuesto_muro;
create trigger trg_presupuesto_muro_texto before insert or update on public.presupuesto_muro
  for each row execute function public.presupuesto_revisar_texto();
drop trigger if exists trg_presupuesto_reportes_texto on public.presupuesto_reportes;
create trigger trg_presupuesto_reportes_texto before insert or update on public.presupuesto_reportes
  for each row execute function public.presupuesto_revisar_texto();
drop trigger if exists trg_presupuesto_obras_texto on public.presupuesto_obras;
create trigger trg_presupuesto_obras_texto before insert or update on public.presupuesto_obras
  for each row execute function public.presupuesto_revisar_texto();
drop trigger if exists trg_presupuesto_promesas_texto on public.presupuesto_promesas;
create trigger trg_presupuesto_promesas_texto before insert or update on public.presupuesto_promesas
  for each row execute function public.presupuesto_revisar_texto();
drop trigger if exists trg_presupuesto_muro_antispam on public.presupuesto_muro;
create trigger trg_presupuesto_muro_antispam before insert on public.presupuesto_muro
  for each row execute function public.presupuesto_muro_antispam();
drop trigger if exists trg_presupuesto_perfil_plan on public.presupuesto_perfiles;
create trigger trg_presupuesto_perfil_plan before update on public.presupuesto_perfiles
  for each row execute function public.presupuesto_perfil_proteger_plan();

do $$
declare t text;
begin
  foreach t in array array[
    'presupuesto_perfiles','presupuesto_colonias','presupuesto_obras',
    'presupuesto_reportes','presupuesto_muro','presupuesto_promesas',
    'presupuesto_solicitudes_folio','presupuesto_fuentes',
    'presupuesto_planes','presupuesto_config','presupuesto_dueno_config',
    'presupuesto_dueno_intentos']
  loop
    execute format('drop trigger if exists trg_%s_actualizado on public.%I', t, t);
    execute format('create trigger trg_%s_actualizado before update on public.%I
                    for each row execute function public.presupuesto_tocar_actualizado()', t, t);
  end loop;
end $$;

-- ---------------------------------------------------------------------
-- 3) PIN DE DUEÑO (sin crear PIN: lo crea Héctor desde la app)
--    Requisito previo: su cuenta ya marcada como 'dueno' en
--    presupuesto_roles (paso manual al final). 5 intentos = bloqueo 15 min.
-- ---------------------------------------------------------------------
create or replace function public.presupuesto_establecer_pin_dueno(
  p_pin_nuevo text, p_pin_actual text default null)
returns boolean language plpgsql security definer set search_path = public as $$
declare v_hash text;
begin
  if not public.presupuesto_es_dueno() then
    raise exception 'Solo el dueño puede crear o cambiar el PIN.';
  end if;
  if p_pin_nuevo !~ '^[0-9]{4,8}$' then
    raise exception 'El PIN debe ser de 4 a 8 números.';
  end if;
  select pin_hash into v_hash from public.presupuesto_dueno_config where id = 1;
  if v_hash is not null and (p_pin_actual is null or v_hash <> crypt(p_pin_actual, v_hash)) then
    raise exception 'PIN actual incorrecto.';
  end if;
  update public.presupuesto_dueno_config
     set pin_hash = crypt(p_pin_nuevo, gen_salt('bf')),
         pin_creado_en = coalesce(pin_creado_en, now())
   where id = 1;
  insert into public.presupuesto_auditoria (actor_id, accion, entidad)
  values (auth.uid(), 'pin_dueno_establecido', 'presupuesto_dueno_config');
  return true;
end $$;

create or replace function public.presupuesto_verificar_pin_dueno(p_pin text)
returns boolean language plpgsql security definer set search_path = public as $$
declare v_hash text; v_intentos smallint; v_bloqueo timestamptz; v_ok boolean;
begin
  if not public.presupuesto_es_dueno() then return false; end if;
  select bloqueado_hasta into v_bloqueo
    from public.presupuesto_dueno_intentos where usuario_id = auth.uid();
  if v_bloqueo is not null and v_bloqueo > now() then return false; end if;
  select pin_hash into v_hash from public.presupuesto_dueno_config where id = 1;
  if v_hash is null then return false; end if;
  v_ok := (v_hash = crypt(p_pin, v_hash));
  if v_ok then
    insert into public.presupuesto_dueno_intentos (usuario_id, intentos, bloqueado_hasta)
    values (auth.uid(), 0, null)
    on conflict (usuario_id) do update set intentos = 0, bloqueado_hasta = null;
  else
    insert into public.presupuesto_dueno_intentos (usuario_id, intentos)
    values (auth.uid(), 1)
    on conflict (usuario_id) do update
      set intentos = public.presupuesto_dueno_intentos.intentos + 1
    returning intentos into v_intentos;
    if v_intentos >= 5 then
      update public.presupuesto_dueno_intentos
         set bloqueado_hasta = now() + interval '15 minutes', intentos = 0
       where usuario_id = auth.uid();
    end if;
  end if;
  return v_ok;
end $$;

create or replace function public.presupuesto_pin_dueno_existe()
returns boolean language sql stable security definer set search_path = public as $$
  select public.presupuesto_es_dueno()
     and exists (select 1 from public.presupuesto_dueno_config
                 where id = 1 and pin_hash is not null);
$$;

-- ---------------------------------------------------------------------
-- 4) RLS: encender candado en TODAS las tablas presupuesto_*
--    En simple: sin política que lo permita, nadie entra. La llave
--    pública de la app no abre nada por sí sola.
-- ---------------------------------------------------------------------
alter table public.presupuesto_perfiles          enable row level security;
alter table public.presupuesto_roles             enable row level security;
alter table public.presupuesto_colonias          enable row level security;
alter table public.presupuesto_obras             enable row level security;
alter table public.presupuesto_reportes          enable row level security;
alter table public.presupuesto_muro              enable row level security;
alter table public.presupuesto_muro_reportes     enable row level security;
alter table public.presupuesto_votos_prioridades enable row level security;
alter table public.presupuesto_promesas          enable row level security;
alter table public.presupuesto_solicitudes_folio enable row level security;
alter table public.presupuesto_fuentes           enable row level security;
alter table public.presupuesto_planes            enable row level security;
alter table public.presupuesto_config            enable row level security;
alter table public.presupuesto_bloqueos          enable row level security;
alter table public.presupuesto_auditoria         enable row level security;
alter table public.presupuesto_dueno_config      enable row level security; -- sin políticas: cerrado
alter table public.presupuesto_dueno_intentos    enable row level security; -- sin políticas: cerrado

-- Permisos base (RLS decide fila por fila encima de esto).
-- Solo se tocan tablas presupuesto_*: las demás apps no se afectan.
revoke all on
  public.presupuesto_perfiles, public.presupuesto_roles,
  public.presupuesto_colonias, public.presupuesto_obras,
  public.presupuesto_reportes, public.presupuesto_muro,
  public.presupuesto_muro_reportes, public.presupuesto_votos_prioridades,
  public.presupuesto_promesas, public.presupuesto_solicitudes_folio,
  public.presupuesto_fuentes, public.presupuesto_planes,
  public.presupuesto_config, public.presupuesto_bloqueos,
  public.presupuesto_auditoria, public.presupuesto_dueno_config,
  public.presupuesto_dueno_intentos
from anon, authenticated;
grant select, insert, update, delete on
  public.presupuesto_perfiles, public.presupuesto_roles,
  public.presupuesto_colonias, public.presupuesto_obras,
  public.presupuesto_reportes, public.presupuesto_muro,
  public.presupuesto_muro_reportes, public.presupuesto_votos_prioridades,
  public.presupuesto_promesas, public.presupuesto_solicitudes_folio,
  public.presupuesto_fuentes, public.presupuesto_planes,
  public.presupuesto_config, public.presupuesto_bloqueos,
  public.presupuesto_auditoria
to authenticated;
grant select on
  public.presupuesto_colonias, public.presupuesto_obras,
  public.presupuesto_muro, public.presupuesto_promesas,
  public.presupuesto_fuentes, public.presupuesto_planes,
  public.presupuesto_config
to anon;
grant usage, select on sequence public.presupuesto_auditoria_id_seq to authenticated;

-- ---------------------------------------------------------------------
-- 5) POLÍTICAS (quién puede ver/crear/editar/borrar cada cosa)
-- ---------------------------------------------------------------------

-- Perfiles: cada quien el suyo; moderación solo lee para moderar.
drop policy if exists presupuesto_perfiles_leer on public.presupuesto_perfiles;
create policy presupuesto_perfiles_leer on public.presupuesto_perfiles
  for select to authenticated
  using (id = auth.uid() or public.presupuesto_es_moderador());
drop policy if exists presupuesto_perfiles_crear on public.presupuesto_perfiles;
create policy presupuesto_perfiles_crear on public.presupuesto_perfiles
  for insert to authenticated
  with check (id = auth.uid() and plan = 'gratis');
drop policy if exists presupuesto_perfiles_editar on public.presupuesto_perfiles;
create policy presupuesto_perfiles_editar on public.presupuesto_perfiles
  for update to authenticated
  using (id = auth.uid() or public.presupuesto_es_dueno())
  with check (id = auth.uid() or public.presupuesto_es_dueno());
drop policy if exists presupuesto_perfiles_borrar on public.presupuesto_perfiles;
create policy presupuesto_perfiles_borrar on public.presupuesto_perfiles
  for delete to authenticated
  using (id = auth.uid() or public.presupuesto_es_dueno());

-- Roles: cada quien ve el suyo; solo el dueño asigna/quita.
drop policy if exists presupuesto_roles_leer on public.presupuesto_roles;
create policy presupuesto_roles_leer on public.presupuesto_roles
  for select to authenticated
  using (usuario_id = auth.uid() or public.presupuesto_es_dueno());
drop policy if exists presupuesto_roles_gestionar on public.presupuesto_roles;
create policy presupuesto_roles_gestionar on public.presupuesto_roles
  for all to authenticated
  using (public.presupuesto_es_dueno())
  with check (public.presupuesto_es_dueno());

-- Colonias: público ve verificadas; vecino propone pendiente; modera aprueba.
drop policy if exists presupuesto_colonias_leer on public.presupuesto_colonias;
create policy presupuesto_colonias_leer on public.presupuesto_colonias
  for select to anon, authenticated
  using (estado = 'verificada' or creada_por = auth.uid()
         or public.presupuesto_es_moderador());
drop policy if exists presupuesto_colonias_crear on public.presupuesto_colonias;
create policy presupuesto_colonias_crear on public.presupuesto_colonias
  for insert to authenticated
  with check (creada_por = auth.uid() and estado = 'pendiente'
              and not public.presupuesto_esta_bloqueado(auth.uid()));
drop policy if exists presupuesto_colonias_editar on public.presupuesto_colonias;
create policy presupuesto_colonias_editar on public.presupuesto_colonias
  for update to authenticated
  using (public.presupuesto_es_moderador())
  with check (public.presupuesto_es_moderador());
drop policy if exists presupuesto_colonias_borrar on public.presupuesto_colonias;
create policy presupuesto_colonias_borrar on public.presupuesto_colonias
  for delete to authenticated using (public.presupuesto_es_dueno());

-- Obras: público ve aprobadas; autor ve/edita las suyas pendientes;
-- moderación aprueba/rechaza/oculta (con fuente, por el CHECK).
drop policy if exists presupuesto_obras_leer on public.presupuesto_obras;
create policy presupuesto_obras_leer on public.presupuesto_obras
  for select to anon, authenticated
  using (estado_revision = 'aprobada' or creada_por = auth.uid()
         or public.presupuesto_es_moderador());
drop policy if exists presupuesto_obras_crear on public.presupuesto_obras;
create policy presupuesto_obras_crear on public.presupuesto_obras
  for insert to authenticated
  with check (creada_por = auth.uid() and estado_revision = 'pendiente'
              and not public.presupuesto_esta_bloqueado(auth.uid()));
drop policy if exists presupuesto_obras_editar_autor on public.presupuesto_obras;
create policy presupuesto_obras_editar_autor on public.presupuesto_obras
  for update to authenticated
  using (creada_por = auth.uid() and estado_revision in ('pendiente','rechazada'))
  with check (creada_por = auth.uid() and estado_revision = 'pendiente');
drop policy if exists presupuesto_obras_moderar on public.presupuesto_obras;
create policy presupuesto_obras_moderar on public.presupuesto_obras
  for update to authenticated
  using (public.presupuesto_es_moderador())
  with check (public.presupuesto_es_moderador());
drop policy if exists presupuesto_obras_borrar on public.presupuesto_obras;
create policy presupuesto_obras_borrar on public.presupuesto_obras
  for delete to authenticated
  using ((creada_por = auth.uid() and estado_revision = 'pendiente')
         or public.presupuesto_es_dueno());

-- Reportes vecinales: privados (autor + moderación). Nunca públicos fila a fila.
drop policy if exists presupuesto_reportes_leer on public.presupuesto_reportes;
create policy presupuesto_reportes_leer on public.presupuesto_reportes
  for select to authenticated
  using (autor_id = auth.uid() or public.presupuesto_es_moderador());
drop policy if exists presupuesto_reportes_crear on public.presupuesto_reportes;
create policy presupuesto_reportes_crear on public.presupuesto_reportes
  for insert to authenticated
  with check (autor_id = auth.uid() and estado = 'recibido'
              and not public.presupuesto_esta_bloqueado(auth.uid()));
drop policy if exists presupuesto_reportes_editar on public.presupuesto_reportes;
create policy presupuesto_reportes_editar on public.presupuesto_reportes
  for update to authenticated
  using (autor_id = auth.uid() or public.presupuesto_es_moderador())
  with check (autor_id = auth.uid() or public.presupuesto_es_moderador());
drop policy if exists presupuesto_reportes_borrar on public.presupuesto_reportes;
create policy presupuesto_reportes_borrar on public.presupuesto_reportes
  for delete to authenticated
  using (autor_id = auth.uid() or public.presupuesto_es_dueno());

-- Muro: público ve aprobado; autor ve lo suyo; nace pendiente sí o sí.
drop policy if exists presupuesto_muro_leer on public.presupuesto_muro;
create policy presupuesto_muro_leer on public.presupuesto_muro
  for select to anon, authenticated
  using (estado = 'aprobado' or autor_id = auth.uid()
         or public.presupuesto_es_moderador());
drop policy if exists presupuesto_muro_crear on public.presupuesto_muro;
create policy presupuesto_muro_crear on public.presupuesto_muro
  for insert to authenticated
  with check (autor_id = auth.uid() and estado = 'pendiente'
              and not public.presupuesto_esta_bloqueado(auth.uid())
              and exists (select 1 from public.presupuesto_perfiles p
                          where p.id = auth.uid() and p.acepta_reglas));
drop policy if exists presupuesto_muro_editar_autor on public.presupuesto_muro;
create policy presupuesto_muro_editar_autor on public.presupuesto_muro
  for update to authenticated
  using (autor_id = auth.uid() and estado in ('pendiente','rechazado'))
  with check (autor_id = auth.uid() and estado = 'pendiente');
drop policy if exists presupuesto_muro_moderar on public.presupuesto_muro;
create policy presupuesto_muro_moderar on public.presupuesto_muro
  for update to authenticated
  using (public.presupuesto_es_moderador())
  with check (public.presupuesto_es_moderador());
drop policy if exists presupuesto_muro_borrar on public.presupuesto_muro;
create policy presupuesto_muro_borrar on public.presupuesto_muro
  for delete to authenticated
  using ((autor_id = auth.uid() and estado = 'pendiente')
         or public.presupuesto_es_dueno());

-- Reportes del muro: reporta quien tenga cuenta; atiende moderación.
drop policy if exists presupuesto_muro_reportes_leer on public.presupuesto_muro_reportes;
create policy presupuesto_muro_reportes_leer on public.presupuesto_muro_reportes
  for select to authenticated
  using (reportante_id = auth.uid() or public.presupuesto_es_moderador());
drop policy if exists presupuesto_muro_reportes_crear on public.presupuesto_muro_reportes;
create policy presupuesto_muro_reportes_crear on public.presupuesto_muro_reportes
  for insert to authenticated
  with check (reportante_id = auth.uid() and estado = 'pendiente');
drop policy if exists presupuesto_muro_reportes_atender on public.presupuesto_muro_reportes;
create policy presupuesto_muro_reportes_atender on public.presupuesto_muro_reportes
  for update to authenticated
  using (public.presupuesto_es_moderador())
  with check (public.presupuesto_es_moderador());

-- Votos: cada quien ve/crea/borra los suyos. Público: solo agregados.
drop policy if exists presupuesto_votos_leer on public.presupuesto_votos_prioridades;
create policy presupuesto_votos_leer on public.presupuesto_votos_prioridades
  for select to authenticated using (usuario_id = auth.uid());
drop policy if exists presupuesto_votos_crear on public.presupuesto_votos_prioridades;
create policy presupuesto_votos_crear on public.presupuesto_votos_prioridades
  for insert to authenticated
  with check (usuario_id = auth.uid()
              and not public.presupuesto_esta_bloqueado(auth.uid()));
drop policy if exists presupuesto_votos_borrar on public.presupuesto_votos_prioridades;
create policy presupuesto_votos_borrar on public.presupuesto_votos_prioridades
  for delete to authenticated using (usuario_id = auth.uid());

-- Promesas: igual que obras (público aprobado con fuente).
drop policy if exists presupuesto_promesas_leer on public.presupuesto_promesas;
create policy presupuesto_promesas_leer on public.presupuesto_promesas
  for select to anon, authenticated
  using (estado_revision = 'aprobada' or creada_por = auth.uid()
         or public.presupuesto_es_moderador());
drop policy if exists presupuesto_promesas_crear on public.presupuesto_promesas;
create policy presupuesto_promesas_crear on public.presupuesto_promesas
  for insert to authenticated
  with check (creada_por = auth.uid() and estado_revision = 'pendiente'
              and not public.presupuesto_esta_bloqueado(auth.uid()));
drop policy if exists presupuesto_promesas_editar_autor on public.presupuesto_promesas;
create policy presupuesto_promesas_editar_autor on public.presupuesto_promesas
  for update to authenticated
  using (creada_por = auth.uid() and estado_revision in ('pendiente','rechazada'))
  with check (creada_por = auth.uid() and estado_revision = 'pendiente');
drop policy if exists presupuesto_promesas_moderar on public.presupuesto_promesas;
create policy presupuesto_promesas_moderar on public.presupuesto_promesas
  for update to authenticated
  using (public.presupuesto_es_moderador())
  with check (public.presupuesto_es_moderador());
drop policy if exists presupuesto_promesas_borrar on public.presupuesto_promesas;
create policy presupuesto_promesas_borrar on public.presupuesto_promesas
  for delete to authenticated
  using ((creada_por = auth.uid() and estado_revision = 'pendiente')
         or public.presupuesto_es_dueno());

-- Solicitudes con folio: SOLO su dueño. Ni moderación ni dueño de la app.
drop policy if exists presupuesto_solicitudes_todo on public.presupuesto_solicitudes_folio;
create policy presupuesto_solicitudes_todo on public.presupuesto_solicitudes_folio
  for all to authenticated
  using (usuario_id = auth.uid())
  with check (usuario_id = auth.uid());

-- Fuentes: público lee verificadas; moderación gestiona el catálogo.
drop policy if exists presupuesto_fuentes_leer on public.presupuesto_fuentes;
create policy presupuesto_fuentes_leer on public.presupuesto_fuentes
  for select to anon, authenticated
  using (estado = 'verificada' or public.presupuesto_es_moderador());
drop policy if exists presupuesto_fuentes_gestionar on public.presupuesto_fuentes;
create policy presupuesto_fuentes_gestionar on public.presupuesto_fuentes
  for all to authenticated
  using (public.presupuesto_es_moderador())
  with check (public.presupuesto_es_moderador());

-- Planes: público lee; SOLO el dueño cambia precios.
drop policy if exists presupuesto_planes_leer on public.presupuesto_planes;
create policy presupuesto_planes_leer on public.presupuesto_planes
  for select to anon, authenticated using (true);
drop policy if exists presupuesto_planes_editar on public.presupuesto_planes;
create policy presupuesto_planes_editar on public.presupuesto_planes
  for update to authenticated
  using (public.presupuesto_es_dueno())
  with check (public.presupuesto_es_dueno());

-- Config: público lee claves públicas; solo el dueño escribe.
drop policy if exists presupuesto_config_leer on public.presupuesto_config;
create policy presupuesto_config_leer on public.presupuesto_config
  for select to anon, authenticated
  using (es_publica or public.presupuesto_es_dueno());
drop policy if exists presupuesto_config_gestionar on public.presupuesto_config;
create policy presupuesto_config_gestionar on public.presupuesto_config
  for all to authenticated
  using (public.presupuesto_es_dueno())
  with check (public.presupuesto_es_dueno());

-- Bloqueos y auditoría: solo moderación/dueño.
drop policy if exists presupuesto_bloqueos_todo on public.presupuesto_bloqueos;
create policy presupuesto_bloqueos_todo on public.presupuesto_bloqueos
  for all to authenticated
  using (public.presupuesto_es_moderador())
  with check (public.presupuesto_es_moderador());
drop policy if exists presupuesto_auditoria_leer on public.presupuesto_auditoria;
create policy presupuesto_auditoria_leer on public.presupuesto_auditoria
  for select to authenticated using (public.presupuesto_es_dueno());
drop policy if exists presupuesto_auditoria_crear on public.presupuesto_auditoria;
create policy presupuesto_auditoria_crear on public.presupuesto_auditoria
  for insert to authenticated
  with check (actor_id = auth.uid() and public.presupuesto_es_moderador());

-- Funciones: quién puede llamarlas desde la app
revoke all on function public.presupuesto_establecer_pin_dueno(text, text) from public, anon;
revoke all on function public.presupuesto_verificar_pin_dueno(text) from public, anon;
revoke all on function public.presupuesto_pin_dueno_existe() from public, anon;
grant execute on function public.presupuesto_establecer_pin_dueno(text, text) to authenticated;
grant execute on function public.presupuesto_verificar_pin_dueno(text) to authenticated;
grant execute on function public.presupuesto_pin_dueno_existe() to authenticated;
grant execute on function public.presupuesto_es_dueno() to authenticated;
grant execute on function public.presupuesto_es_moderador() to authenticated;

-- ---------------------------------------------------------------------
-- 6) VISTAS PÚBLICAS SEGURAS: agregados con retraso + cola de moderación
--    Retraso 24 h y mínimo 5 para que nadie identifique a una persona
--    ni siga a nadie en vivo. Sin nombres, sin folios, sin domicilios.
-- ---------------------------------------------------------------------
create or replace view public.presupuesto_agregado_prioridades as
select colonia_id, periodo, prioridad, count(*)::int as votos
from public.presupuesto_votos_prioridades
where creado_en < now() - interval '24 hours'
group by colonia_id, periodo, prioridad
having count(*) >= 5;

create or replace view public.presupuesto_agregado_reportes as
select colonia_id, tipo, estado, count(*)::int as total,
       date_trunc('month', creado_en)::date as mes
from public.presupuesto_reportes
where creado_en < now() - interval '24 hours'
group by colonia_id, tipo, estado, date_trunc('month', creado_en)
having count(*) >= 5;

create or replace view public.presupuesto_agregado_solicitudes as
select dependencia, estado, count(*)::int as total,
       date_trunc('month', creado_en)::date as mes
from public.presupuesto_solicitudes_folio
where compartir_agregado and creado_en < now() - interval '24 hours'
group by dependencia, estado, date_trunc('month', creado_en)
having count(*) >= 5;

create or replace view public.presupuesto_agregado_obras as
select colonia_id, estado_obra, count(*)::int as total,
       coalesce(sum(monto_aprobado), 0) as monto_aprobado_total,
       max(fecha_corte) as fecha_corte_mas_reciente
from public.presupuesto_obras
where estado_revision = 'aprobada'
group by colonia_id, estado_obra;

-- Cola única de revisión (solo la ve moderación; el WHERE lo garantiza
-- aunque la vista lea con permisos del dueño de la vista).
create or replace view public.presupuesto_moderacion_cola as
select * from (
  select 'muro' as tipo, id, colonia_id, autor_id as autor, texto as resumen, creado_en
  from public.presupuesto_muro where estado = 'pendiente'
  union all
  select 'obra', id, colonia_id, creada_por, titulo, creado_en
  from public.presupuesto_obras where estado_revision = 'pendiente'
  union all
  select 'promesa', id, colonia_id, creada_por, titulo, creado_en
  from public.presupuesto_promesas where estado_revision = 'pendiente'
  union all
  select 'colonia', id, id, creada_por, nombre, creado_en
  from public.presupuesto_colonias where estado = 'pendiente'
  union all
  select 'reporte_muro', r.id, m.colonia_id, r.reportante_id, r.motivo, r.creado_en
  from public.presupuesto_muro_reportes r
  join public.presupuesto_muro m on m.id = r.publicacion_id
  where r.estado = 'pendiente'
) cola
where public.presupuesto_es_moderador();
revoke all on public.presupuesto_agregado_prioridades,
              public.presupuesto_agregado_reportes,
              public.presupuesto_agregado_solicitudes,
              public.presupuesto_agregado_obras,
              public.presupuesto_moderacion_cola from public, anon, authenticated;
grant select on public.presupuesto_agregado_prioridades,
                public.presupuesto_agregado_reportes,
                public.presupuesto_agregado_solicitudes,
                public.presupuesto_agregado_obras
  to anon, authenticated;
grant select on public.presupuesto_moderacion_cola to authenticated;

-- ---------------------------------------------------------------------
-- 7) PASOS MANUALES DESPUÉS DE EJECUTAR (con Héctor, en su celular/panel)
-- ---------------------------------------------------------------------
-- a) Héctor entra UNA vez a la app v2.0 con su Google (cuenta suya).
-- b) En el panel Supabase > Authentication > Users, copiar su UUID y
--    correr SOLO esto (reemplazando el UUID), para marcarlo dueño:
--
--    insert into public.presupuesto_roles (usuario_id, rol)
--    values ('UUID-DE-HECTOR', 'dueno')
--    on conflict (usuario_id) do update set rol = 'dueno', activo = true;
--
--    (Nadie puede auto-nombrarse dueño desde la app: por eso es manual.
--     Así tampoco hace falta crear ningún PIN en este archivo.)
-- c) Héctor crea su PIN de dueño 👑 dentro de la app (4-8 números).
--    No mandarlo por chat a nadie, ni a Muse.
-- d) Moderadores (si Héctor quiere): él los agrega desde su panel de
--    dueño en la app, o con el mismo insert cambiando rol='moderador'.
-- e) Auth en el panel: encender Google; Facebook solo cuando la app de
--    Meta esté verificada a nombre de Héctor; correo con enlace mágico
--    como respaldo. WhatsApp/OTP telefónico NO en v2.0 (cuesta por SMS).
--    Invitado = sin cuenta, solo lee lo público aprobado y agregados.
-- f) Respaldo: plan Free NO trae respaldos automáticos. Exportar las
--    tablas presupuesto_* cada semana (panel > Database > Backups no
--    aplica en Free: usar exportación CSV/SQL programada) y guardar
--    copia fuera de Supabase.
-- g) Verificación rápida tras ejecutar: en Table Editor deben aparecer
--    solo las tablas presupuesto_* nuevas, todas con RLS encendido, y
--    las apps taller/familia/robots/espejo/gemelo seguir abriendo igual.
-- =====================================================================
