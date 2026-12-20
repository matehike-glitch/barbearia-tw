create extension if not exists pgcrypto;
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
