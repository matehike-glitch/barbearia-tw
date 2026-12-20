-- ============================================================
-- Barbearia TW — banco online (Supabase)
-- Cole este arquivo inteiro no SQL Editor do Supabase e clique em RUN.
-- Depois, defina o PIN do chefe rodando (só aqui no SQL Editor):
--   select definir_pin_chefe('SEU_PIN_DE_4_DIGITOS');
-- ============================================================

create extension if not exists pgcrypto;

-- ---------- Tabelas ----------
create table if not exists config (
  id int primary key default 1 check (id = 1),
  whatsapp text not null default '5569993451539',
  instagram text not null default 'twobarbeiro',
  horario text not null default 'Horário exemplo — altere no painel',
  endereco text not null default 'Endereço exemplo — altere no painel',
  premio text not null default '1 corte grátis',
  meta_carimbos int not null default 10,
  promo_ativa boolean not null default true,
  promo_titulo text not null default 'Promoção do dia',
  promo_texto text not null default 'Corte + barba por R$ 44,90 só hoje!',
  promo_validade text not null default 'Válido somente hoje, com agendamento pelo WhatsApp.',
  infinitepay_link text not null default ''
);

create table if not exists planos (
  id uuid primary key default gen_random_uuid(),
  nome text not null,
  preco numeric(10,2) not null,
  descricao text not null default '',
  beneficios text[] not null default '{}',
  cortes_mes int,               -- null = ilimitado
  destaque boolean not null default false,
  selo text not null default '',
  ativo boolean not null default true,
  ordem int not null default 0
);

create table if not exists barbeiros (
  id uuid primary key default gen_random_uuid(),
  nome text not null,
  pin_hash text,                -- hash bcrypt, nunca PIN puro
  chefe boolean not null default false,
  ativo boolean not null default true,
  criado_em timestamptz not null default now()
);

create table if not exists sessoes_barbeiro (
  token uuid primary key default gen_random_uuid(),
  barbeiro_id uuid not null references barbeiros(id) on delete cascade,
  expira_em timestamptz not null default (now() + interval '12 hours')
);

create table if not exists clientes (
  id uuid primary key default gen_random_uuid(),
  nome text not null,
  nome_norm text not null,
  whatsapp text not null unique,          -- só dígitos, com DDD
  codigo_indicacao text not null unique,
  criado_em timestamptz not null default now()
);

create table if not exists carimbos (
  id uuid primary key default gen_random_uuid(),
  cliente_id uuid not null references clientes(id) on delete cascade,
  barbeiro_id uuid references barbeiros(id),
  tipo text not null check (tipo in ('corte','indicacao','resgate')),
  ref text unique,              -- trava duplicidade (ex.: 'indicacao:<id>')
  criado_em timestamptz not null default now()
);

create table if not exists assinaturas (
  id uuid primary key default gen_random_uuid(),
  cliente_id uuid not null references clientes(id) on delete cascade,
  plano_id uuid not null references planos(id),
  barbeiro_id uuid not null references barbeiros(id),
  status text not null default 'pendente'
    check (status in ('pendente','ativa','vencida','pausada','cancelada')),
  pagamento_status text not null default 'pendente'
    check (pagamento_status in ('pendente','pago','recusado')),
  cortes_usados int not null default 0,
  inicio timestamptz,
  fim timestamptz,
  criado_em timestamptz not null default now()
);

create table if not exists indicacoes (
  id uuid primary key default gen_random_uuid(),
  indicador_id uuid not null references clientes(id) on delete cascade,
  indicado_id uuid not null unique references clientes(id) on delete cascade,
  status text not null default 'pendente' check (status in ('pendente','creditada')),
  criado_em timestamptz not null default now(),
  creditada_em timestamptz
);

insert into config (id) values (1) on conflict (id) do nothing;

insert into planos (nome, preco, descricao, beneficios, cortes_mes, destaque, selo, ordem)
select * from (values
  ('Essencial', 59.90, 'Para manter o corte sempre alinhado.',
   array['2 cortes por mês','Acabamento na navalha','Agendamento prioritário no WhatsApp'], 2, false, '', 1),
  ('Ilimitado', 99.90, 'Corte quantas vezes quiser, o mês inteiro.',
   array['Cortes ilimitados no mês','Acabamento na navalha','Sobrancelha inclusa','Agendamento prioritário no WhatsApp'], null, true, 'Mais escolhido', 2),
  ('Corte + Barba', 139.90, 'O pacote completo para cabelo e barba.',
   array['Cortes ilimitados no mês','Barba ilimitada no mês','Toalha quente e navalha','Agendamento prioritário no WhatsApp'], null, false, '', 3)
) as v(nome, preco, descricao, beneficios, cortes_mes, destaque, selo, ordem)
where not exists (select 1 from planos);

insert into barbeiros (nome, chefe)
select 'Thiago Willian', true
where not exists (select 1 from barbeiros where chefe);

-- ---------- Auxiliares ----------
create or replace function normalizar_nome(t text) returns text
language sql immutable as $$
  select regexp_replace(
           translate(lower(coalesce(t,'')),
             'áàâãäéèêëíìîïóòôõöúùûüçñ',
             'aaaaaeeeeiiiiooooouuuucn'),
           '\s+', ' ', 'g')
$$;

create or replace function normalizar_whats(t text) returns text
language sql immutable as $$
  select case
    when length(regexp_replace(coalesce(t,''), '\D', '', 'g')) = 13
     and left(regexp_replace(coalesce(t,''), '\D', '', 'g'), 2) = '55'
    then substring(regexp_replace(coalesce(t,''), '\D', '', 'g') from 3)
    else regexp_replace(coalesce(t,''), '\D', '', 'g')
  end
$$;

-- Define/troca o PIN do chefe. NÃO é liberada para o site:
-- rode só no SQL Editor do Supabase:  select definir_pin_chefe('SEU_PIN');
create or replace function definir_pin_chefe(p_pin text) returns text
language plpgsql security definer set search_path = public as $$
begin
  if p_pin !~ '^\d{4}$' then raise exception 'PIN precisa ter 4 dígitos'; end if;
  update barbeiros set pin_hash = crypt(p_pin, gen_salt('bf')) where chefe;
  return 'PIN do chefe definido.';
end $$;
revoke all on function definir_pin_chefe(text) from public, anon, authenticated;

create or replace function sessao_barbeiro(p_token uuid)
returns barbeiros language sql security definer set search_path = public as $$
  select b.* from sessoes_barbeiro s
  join barbeiros b on b.id = s.barbeiro_id
  where s.token = p_token and s.expira_em > now() and b.ativo
  limit 1
$$;

-- ---------- Login do barbeiro (PIN conferido no servidor) ----------
create or replace function login_barbeiro(p_barbeiro uuid, p_pin text)
returns json language plpgsql security definer set search_path = public as $$
declare b barbeiros; t uuid;
begin
  select * into b from barbeiros where id = p_barbeiro and ativo;
  if b.id is null or b.pin_hash is null or b.pin_hash <> crypt(p_pin, b.pin_hash) then
    return json_build_object('ok', false, 'erro', 'PIN incorreto');
  end if;
  delete from sessoes_barbeiro where expira_em <= now();
  insert into sessoes_barbeiro (barbeiro_id) values (b.id) returning token into t;
  return json_build_object('ok', true, 'token', t, 'nome', b.nome,
                           'chefe', b.chefe, 'expira_em', now() + interval '12 hours');
end $$;

create or replace function listar_barbeiros() returns json
language sql security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object('id', id, 'nome', nome, 'chefe', chefe)
                           order by chefe desc, nome), '[]'::json)
  from barbeiros where ativo
$$;

-- ---------- Cliente / cartão ----------
create or replace function cadastrar_cliente(p_nome text, p_whats text, p_indicacao text default null)
returns json language plpgsql security definer set search_path = public as $$
declare c clientes; ind clientes; w text := normalizar_whats(p_whats);
begin
  if length(w) < 10 or length(trim(p_nome)) < 2 then
    return json_build_object('ok', false, 'erro', 'dados_incorretos');
  end if;
  select * into c from clientes where whatsapp = w;
  if c.id is not null then
    if c.nome_norm <> trim(normalizar_nome(p_nome)) then
      return json_build_object('ok', false, 'erro', 'dados_incorretos');
    end if;
    return json_build_object('ok', true, 'cliente_id', c.id, 'nome', c.nome,
                             'codigo_indicacao', c.codigo_indicacao);
  end if;
  insert into clientes (nome, nome_norm, whatsapp, codigo_indicacao)
  values (trim(p_nome), trim(normalizar_nome(p_nome)), w,
          'TW-' || upper(substr(md5(random()::text || w), 1, 6)))
  returning * into c;
  if p_indicacao is not null and p_indicacao <> '' then
    select * into ind from clientes where codigo_indicacao = upper(trim(p_indicacao));
    if ind.id is not null and ind.id <> c.id then
      insert into indicacoes (indicador_id, indicado_id) values (ind.id, c.id)
      on conflict (indicado_id) do nothing;
    end if;
  end if;
  return json_build_object('ok', true, 'cliente_id', c.id, 'nome', c.nome,
                           'codigo_indicacao', c.codigo_indicacao);
end $$;

create or replace function assinatura_atual(p_cliente uuid) returns assinaturas
language sql security definer set search_path = public as $$
  select * from assinaturas where cliente_id = p_cliente
  order by criado_em desc limit 1
$$;

create or replace function meu_cartao(p_cliente uuid, p_nome text, p_whats text)
returns json language plpgsql security definer set search_path = public as $$
declare c clientes; a assinaturas; pl planos; ba barbeiros;
        total int; pode boolean; motivo text;
begin
  select * into c from clientes where id = p_cliente;
  if c.id is null
     or c.nome_norm <> trim(normalizar_nome(p_nome))
     or c.whatsapp <> normalizar_whats(p_whats) then
    return json_build_object('ok', false, 'erro', 'dados_incorretos');
  end if;
  select count(*) filter (where tipo in ('corte','indicacao'))
       - 10 * count(*) filter (where tipo = 'resgate')
    into total from carimbos where cliente_id = c.id;
  a := assinatura_atual(c.id);
  if a.id is null then
    return json_build_object('ok', true, 'nome', c.nome, 'carimbos', total,
      'codigo_indicacao', c.codigo_indicacao,
      'carimbo_tipos', (select coalesce(json_agg(tipo order by criado_em), '[]'::json)
                        from (select tipo, criado_em from carimbos
                              where cliente_id = c.id and tipo in ('corte','indicacao')
                              order by criado_em desc limit 10) s),
      'assinatura', null);
  end if;
  select * into pl from planos where id = a.plano_id;
  select * into ba from barbeiros where id = a.barbeiro_id;
  pode := a.pagamento_status = 'pago' and a.status = 'ativa'
          and a.fim > now()
          and (pl.cortes_mes is null or a.cortes_usados < pl.cortes_mes);
  motivo := case
    when a.pagamento_status <> 'pago' then 'pagamento pendente'
    when a.status <> 'ativa' or a.fim <= now() then 'assinatura vencida ou pausada'
    when pl.cortes_mes is not null and a.cortes_usados >= pl.cortes_mes then 'sem cortes restantes neste mês'
    else '' end;
  return json_build_object('ok', true, 'nome', c.nome, 'carimbos', total,
    'codigo_indicacao', c.codigo_indicacao,
    'carimbo_tipos', (select coalesce(json_agg(tipo order by criado_em), '[]'::json)
                      from (select tipo, criado_em from carimbos
                            where cliente_id = c.id and tipo in ('corte','indicacao')
                            order by criado_em desc limit 10) s),
    'assinatura', json_build_object(
      'plano', pl.nome, 'barbeiro', ba.nome, 'pode_cortar', pode,
      'motivo', motivo, 'cortes_usados', a.cortes_usados,
      'cortes_mes', pl.cortes_mes, 'fim', a.fim,
      'pagamento_status', a.pagamento_status));
end $$;

-- ---------- Assinar + pagamento + indicação automática ----------
create or replace function assinar(p_cliente uuid, p_nome text, p_whats text,
                                   p_plano uuid, p_barbeiro uuid)
returns json language plpgsql security definer set search_path = public as $$
declare c clientes; a assinaturas; link text;
begin
  select * into c from clientes where id = p_cliente;
  if c.id is null or c.nome_norm <> trim(normalizar_nome(p_nome))
     or c.whatsapp <> normalizar_whats(p_whats) then
    return json_build_object('ok', false, 'erro', 'dados_incorretos');
  end if;
  insert into assinaturas (cliente_id, plano_id, barbeiro_id)
  values (c.id, p_plano, p_barbeiro) returning * into a;
  select infinitepay_link into link from config where id = 1;
  return json_build_object('ok', true, 'assinatura_id', a.id,
                           'infinitepay_link', coalesce(link, ''));
end $$;

-- Credita a indicação 👥 uma única vez, só após pagamento confirmado.
create or replace function creditar_indicacao(p_indicado uuid) returns void
language plpgsql security definer set search_path = public as $$
declare i indicacoes;
begin
  select * into i from indicacoes
   where indicado_id = p_indicado and status = 'pendente' for update;
  if i.id is null then return; end if;
  insert into carimbos (cliente_id, tipo, ref)
  values (i.indicador_id, 'indicacao', 'indicacao:' || i.id)
  on conflict (ref) do nothing;
  update indicacoes set status = 'creditada', creditada_em = now() where id = i.id;
end $$;
revoke all on function creditar_indicacao(uuid) from public, anon, authenticated;

-- Marca pago e ativa. Chamada pelo webhook da InfinitePay (service_role)
-- ou pelo chefe no painel (chefe_confirmar_pagamento). Não é pública.
create or replace function confirmar_pagamento(p_assinatura uuid) returns json
language plpgsql security definer set search_path = public as $$
declare a assinaturas;
begin
  update assinaturas
     set pagamento_status = 'pago', status = 'ativa',
         inicio = coalesce(inicio, now()),
         fim = coalesce(fim, now() + interval '1 month')
   where id = p_assinatura returning * into a;
  if a.id is null then return json_build_object('ok', false); end if;
  perform creditar_indicacao(a.cliente_id);
  return json_build_object('ok', true);
end $$;
revoke all on function confirmar_pagamento(uuid) from public, anon, authenticated;

create or replace function chefe_confirmar_pagamento(p_token uuid, p_assinatura uuid)
returns json language plpgsql security definer set search_path = public as $$
declare b barbeiros;
begin
  b := sessao_barbeiro(p_token);
  if b.id is null or not b.chefe then
    return json_build_object('ok', false, 'erro', 'só o chefe');
  end if;
  return confirmar_pagamento(p_assinatura);
end $$;

-- ---------- Carimbar (barbeiro logado) ----------
create or replace function carimbar(p_token uuid, p_cliente uuid)
returns json language plpgsql security definer set search_path = public as $$
declare b barbeiros; c clientes; a assinaturas; pl planos; ba barbeiros; total int;
begin
  b := sessao_barbeiro(p_token);
  if b.id is null then return json_build_object('ok', false, 'erro', 'sessão expirada — entre de novo'); end if;
  select * into c from clientes where id = p_cliente;
  if c.id is null then return json_build_object('ok', false, 'erro', 'dados_incorretos'); end if;
  a := assinatura_atual(c.id);
  if a.id is not null and a.pagamento_status = 'pago' and a.status = 'ativa' and a.fim > now() then
    if a.barbeiro_id <> b.id then
      select * into ba from barbeiros where id = a.barbeiro_id;
      return json_build_object('ok', false, 'erro',
        'Assinatura feita com ' || ba.nome || ' — só pode cortar com ele',
        'cliente', c.nome);
    end if;
    select * into pl from planos where id = a.plano_id;
    if pl.cortes_mes is not null and a.cortes_usados >= pl.cortes_mes then
      return json_build_object('ok', false, 'erro', 'Não pode cortar — sem cortes restantes neste mês',
                               'cliente', c.nome);
    end if;
    update assinaturas set cortes_usados = cortes_usados + 1 where id = a.id;
  elsif a.id is not null and a.pagamento_status = 'pago' then
    return json_build_object('ok', false, 'erro', 'Não pode cortar — assinatura vencida ou pausada',
                             'cliente', c.nome);
  end if;
  insert into carimbos (cliente_id, barbeiro_id, tipo) values (c.id, b.id, 'corte');
  select count(*) filter (where tipo in ('corte','indicacao'))
       - 10 * count(*) filter (where tipo = 'resgate')
    into total from carimbos where cliente_id = c.id;
  return json_build_object('ok', true, 'cliente', c.nome, 'carimbos', total,
                           'barbeiro', b.nome);
end $$;

create or replace function carimbar_manual(p_token uuid, p_nome text, p_whats text)
returns json language plpgsql security definer set search_path = public as $$
declare c clientes;
begin
  select * into c from clientes where whatsapp = normalizar_whats(p_whats);
  if c.id is null or c.nome_norm <> trim(normalizar_nome(p_nome)) then
    return json_build_object('ok', false, 'erro', 'dados_incorretos');
  end if;
  return carimbar(p_token, c.id);
end $$;

-- Bônus 👥 manual: amigo fez serviço avulso, barbeiro confirma.
create or replace function bonus_indicacao_manual(p_token uuid, p_nome text, p_whats text)
returns json language plpgsql security definer set search_path = public as $$
declare b barbeiros; c clientes;
begin
  b := sessao_barbeiro(p_token);
  if b.id is null then return json_build_object('ok', false, 'erro', 'sessão expirada — entre de novo'); end if;
  select * into c from clientes where whatsapp = normalizar_whats(p_whats);
  if c.id is null or c.nome_norm <> trim(normalizar_nome(p_nome)) then
    return json_build_object('ok', false, 'erro', 'dados_incorretos');
  end if;
  insert into carimbos (cliente_id, barbeiro_id, tipo) values (c.id, b.id, 'indicacao');
  return json_build_object('ok', true, 'cliente', c.nome);
end $$;

create or replace function resgatar_premio(p_token uuid, p_cliente uuid)
returns json language plpgsql security definer set search_path = public as $$
declare b barbeiros; total int;
begin
  b := sessao_barbeiro(p_token);
  if b.id is null then return json_build_object('ok', false, 'erro', 'sessão expirada — entre de novo'); end if;
  select count(*) filter (where tipo in ('corte','indicacao'))
       - 10 * count(*) filter (where tipo = 'resgate')
    into total from carimbos where cliente_id = p_cliente;
  if total < 10 then return json_build_object('ok', false, 'erro', 'ainda não completou 10 carimbos'); end if;
  insert into carimbos (cliente_id, barbeiro_id, tipo) values (p_cliente, b.id, 'resgate');
  return json_build_object('ok', true);
end $$;

-- ---------- Painel do chefe ----------
create or replace function chefe_salvar_config(p_token uuid, p jsonb) returns json
language plpgsql security definer set search_path = public as $$
declare b barbeiros;
begin
  b := sessao_barbeiro(p_token);
  if b.id is null or not b.chefe then return json_build_object('ok', false, 'erro', 'só o chefe'); end if;
  update config set
    horario = coalesce(p->>'horario', horario),
    endereco = coalesce(p->>'endereco', endereco),
    premio = coalesce(p->>'premio', premio),
    promo_ativa = coalesce((p->>'promo_ativa')::boolean, promo_ativa),
    promo_titulo = coalesce(p->>'promo_titulo', promo_titulo),
    promo_texto = coalesce(p->>'promo_texto', promo_texto),
    promo_validade = coalesce(p->>'promo_validade', promo_validade),
    infinitepay_link = coalesce(p->>'infinitepay_link', infinitepay_link)
  where id = 1;
  return json_build_object('ok', true);
end $$;

create or replace function chefe_salvar_plano(p_token uuid, p_plano uuid, p_preco numeric, p_nome text)
returns json language plpgsql security definer set search_path = public as $$
declare b barbeiros;
begin
  b := sessao_barbeiro(p_token);
  if b.id is null or not b.chefe then return json_build_object('ok', false, 'erro', 'só o chefe'); end if;
  update planos set preco = p_preco, nome = coalesce(nullif(trim(p_nome), ''), nome)
   where id = p_plano;
  return json_build_object('ok', true);
end $$;

create or replace function chefe_cadastrar_barbeiro(p_token uuid, p_nome text, p_pin text)
returns json language plpgsql security definer set search_path = public as $$
declare b barbeiros; n int;
begin
  b := sessao_barbeiro(p_token);
  if b.id is null or not b.chefe then return json_build_object('ok', false, 'erro', 'só o chefe'); end if;
  if p_pin !~ '^\d{4}$' then return json_build_object('ok', false, 'erro', 'PIN precisa ter 4 dígitos'); end if;
  select count(*) into n from barbeiros where ativo and not chefe;
  if n >= 10 then return json_build_object('ok', false, 'erro', 'limite de 10 barbeiros funcionários'); end if;
  if exists (select 1 from barbeiros where ativo and pin_hash = crypt(p_pin, pin_hash)) then
    return json_build_object('ok', false, 'erro', 'esse PIN já está em uso');
  end if;
  insert into barbeiros (nome, pin_hash) values (trim(p_nome), crypt(p_pin, gen_salt('bf')));
  return json_build_object('ok', true);
end $$;

create or replace function chefe_desativar_barbeiro(p_token uuid, p_barbeiro uuid)
returns json language plpgsql security definer set search_path = public as $$
declare b barbeiros;
begin
  b := sessao_barbeiro(p_token);
  if b.id is null or not b.chefe then return json_build_object('ok', false, 'erro', 'só o chefe'); end if;
  update barbeiros set ativo = false where id = p_barbeiro and not chefe;
  delete from sessoes_barbeiro where barbeiro_id = p_barbeiro;
  return json_build_object('ok', true);
end $$;

create or replace function chefe_listar(p_token uuid) returns json
language plpgsql security definer set search_path = public as $$
declare b barbeiros;
begin
  b := sessao_barbeiro(p_token);
  if b.id is null or not b.chefe then return json_build_object('ok', false, 'erro', 'só o chefe'); end if;
  return json_build_object('ok', true,
    'assinaturas', (select coalesce(json_agg(json_build_object(
        'id', a.id, 'cliente', c.nome, 'whatsapp', c.whatsapp, 'plano', pl.nome,
        'barbeiro', ba.nome, 'status', a.status,
        'pagamento_status', a.pagamento_status, 'cortes_usados', a.cortes_usados,
        'fim', a.fim) order by a.criado_em desc), '[]'::json)
      from assinaturas a
      join clientes c on c.id = a.cliente_id
      join planos pl on pl.id = a.plano_id
      join barbeiros ba on ba.id = a.barbeiro_id),
    'clientes', (select coalesce(json_agg(json_build_object(
        'nome', c.nome, 'whatsapp', c.whatsapp,
        'carimbos', (select count(*) filter (where tipo in ('corte','indicacao'))
                          - 10 * count(*) filter (where tipo = 'resgate')
                     from carimbos where cliente_id = c.id),
        'ultimo_carimbo', (select max(criado_em) from carimbos where cliente_id = c.id)
        ) order by c.nome), '[]'::json)
      from clientes c));
end $$;

-- ---------- RLS: site só lê config/planos; o resto é via funções ----------
alter table config enable row level security;
alter table planos enable row level security;
alter table barbeiros enable row level security;
alter table sessoes_barbeiro enable row level security;
alter table clientes enable row level security;
alter table carimbos enable row level security;
alter table assinaturas enable row level security;
alter table indicacoes enable row level security;

drop policy if exists "config publica" on config;
create policy "config publica" on config for select using (true);
drop policy if exists "planos publicos" on planos;
create policy "planos publicos" on planos for select using (ativo);

grant execute on function
  login_barbeiro(uuid, text), listar_barbeiros(),
  cadastrar_cliente(text, text, text), meu_cartao(uuid, text, text),
  assinar(uuid, text, text, uuid, uuid),
  carimbar(uuid, uuid), carimbar_manual(uuid, text, text),
  bonus_indicacao_manual(uuid, text, text), resgatar_premio(uuid, uuid),
  chefe_confirmar_pagamento(uuid, uuid), chefe_salvar_config(uuid, jsonb),
  chefe_salvar_plano(uuid, uuid, numeric, text),
  chefe_cadastrar_barbeiro(uuid, text, text),
  chefe_desativar_barbeiro(uuid, uuid), chefe_listar(uuid)
to anon, authenticated;
