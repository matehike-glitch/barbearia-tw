-- Barbearia TW — segurança: foto do cliente + código no WhatsApp
-- Cole no SQL Editor do Supabase e RUN (ou execute via pg_net do raw).
-- Cliente que já existe: no próximo acesso pede o código uma vez;
-- o barbeiro vê o código na busca/painel e manda no WhatsApp dele.

alter extension pgcrypto set schema public;
alter table clientes add column if not exists foto text;

create table if not exists dispositivos_cliente (
  token uuid primary key default gen_random_uuid(),
  cliente_id uuid not null references clientes(id) on delete cascade,
  criado_em timestamptz not null default now(),
  expira_em timestamptz not null default (now() + interval '180 days')
);

create table if not exists codigos_acesso (
  id uuid primary key default gen_random_uuid(),
  cliente_id uuid not null references clientes(id) on delete cascade,
  codigo text not null,
  codigo_hash text not null,
  tentativas int not null default 0,
  usado boolean not null default false,
  criado_em timestamptz not null default now(),
  expira_em timestamptz not null default (now() + interval '10 minutes')
);

alter table dispositivos_cliente enable row level security;
alter table codigos_acesso enable row level security;

-- Assinaturas antigas saem para não dar ambiguidade no PostgREST.
drop function if exists cadastrar_cliente(text, text, text);
drop function if exists meu_cartao(uuid, text, text);
drop function if exists assinar(uuid, text, text, uuid, uuid);


create or replace function dispositivo_confiavel(p_cliente uuid, p_dispositivo uuid)
returns boolean language sql security definer set search_path = public as $$
  select p_dispositivo is not null and exists (
    select 1 from dispositivos_cliente
    where token = p_dispositivo and cliente_id = p_cliente and expira_em > now())
$$;
revoke all on function dispositivo_confiavel(uuid, uuid) from public, anon, authenticated;

create or replace function cadastrar_cliente(p_nome text, p_whats text,
  p_indicacao text default null, p_dispositivo uuid default null)
returns json language plpgsql security definer set search_path = public as $$
declare c clientes; ind clientes; w text := normalizar_whats(p_whats); t uuid;
begin
  if length(w) < 10 or length(trim(p_nome)) < 2 then
    return json_build_object('ok', false, 'erro', 'dados_incorretos');
  end if;
  select * into c from clientes where whatsapp = w;
  if c.id is not null then
    if c.nome_norm <> trim(normalizar_nome(p_nome)) then
      return json_build_object('ok', false, 'erro', 'dados_incorretos');
    end if;
    -- Cliente que já existe: só abre em celular de confiança.
    if not dispositivo_confiavel(c.id, p_dispositivo) then
      return json_build_object('ok', false, 'erro', 'codigo_necessario', 'nome', c.nome);
    end if;
    return json_build_object('ok', true, 'cliente_id', c.id, 'nome', c.nome,
                             'codigo_indicacao', c.codigo_indicacao, 'foto', c.foto,
                             'dispositivo_token', p_dispositivo);
  end if;
  insert into clientes (nome, nome_norm, whatsapp, codigo_indicacao)
  values (trim(p_nome), trim(normalizar_nome(p_nome)), w,
          'TW-' || upper(substr(md5(random()::text || w), 1, 6)))
  returning * into c;
  -- Primeiro celular do cliente novo já entra como de confiança.
  insert into dispositivos_cliente (cliente_id) values (c.id) returning token into t;
  if p_indicacao is not null and p_indicacao <> '' then
    select * into ind from clientes where codigo_indicacao = upper(trim(p_indicacao));
    if ind.id is not null and ind.id <> c.id then
      insert into indicacoes (indicador_id, indicado_id) values (ind.id, c.id)
      on conflict (indicado_id) do nothing;
    end if;
  end if;
  return json_build_object('ok', true, 'cliente_id', c.id, 'nome', c.nome,
                           'codigo_indicacao', c.codigo_indicacao, 'foto', c.foto,
                           'dispositivo_token', t);
end $$;

revoke all on function dispositivo_confiavel(uuid, uuid) from public, anon, authenticated;

create or replace function cadastrar_cliente(p_nome text, p_whats text,
  p_indicacao text default null, p_dispositivo uuid default null)
returns json language plpgsql security definer set search_path = public as $$
declare c clientes; ind clientes; w text := normalizar_whats(p_whats); t uuid;
begin
  if length(w) < 10 or length(trim(p_nome)) < 2 then
    return json_build_object('ok', false, 'erro', 'dados_incorretos');
  end if;
  select * into c from clientes where whatsapp = w;
  if c.id is not null then
    if c.nome_norm <> trim(normalizar_nome(p_nome)) then
      return json_build_object('ok', false, 'erro', 'dados_incorretos');
    end if;
    -- Cliente que já existe: só abre em celular de confiança.
    if not dispositivo_confiavel(c.id, p_dispositivo) then
      return json_build_object('ok', false, 'erro', 'codigo_necessario', 'nome', c.nome);
    end if;
    return json_build_object('ok', true, 'cliente_id', c.id, 'nome', c.nome,
                             'codigo_indicacao', c.codigo_indicacao, 'foto', c.foto,
                             'dispositivo_token', p_dispositivo);
  end if;
  insert into clientes (nome, nome_norm, whatsapp, codigo_indicacao)
  values (trim(p_nome), trim(normalizar_nome(p_nome)), w,
          'TW-' || upper(substr(md5(random()::text || w), 1, 6)))
  returning * into c;
  -- Primeiro celular do cliente novo já entra como de confiança.
  insert into dispositivos_cliente (cliente_id) values (c.id) returning token into t;
  if p_indicacao is not null and p_indicacao <> '' then
    select * into ind from clientes where codigo_indicacao = upper(trim(p_indicacao));
    if ind.id is not null and ind.id <> c.id then
      insert into indicacoes (indicador_id, indicado_id) values (ind.id, c.id)
      on conflict (indicado_id) do nothing;
    end if;
  end if;
  return json_build_object('ok', true, 'cliente_id', c.id, 'nome', c.nome,
                           'codigo_indicacao', c.codigo_indicacao, 'foto', c.foto,
                           'dispositivo_token', t);
end $$;

create or replace function meu_cartao(p_cliente uuid, p_nome text, p_whats text,
                                       p_dispositivo uuid default null)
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
  if not dispositivo_confiavel(c.id, p_dispositivo) then
    return json_build_object('ok', false, 'erro', 'codigo_necessario', 'nome', c.nome);
  end if;
  select count(*) filter (where tipo in ('corte','indicacao'))
       - 10 * count(*) filter (where tipo = 'resgate')
    into total from carimbos where cliente_id = c.id;
  a := assinatura_atual(c.id);
  if a.id is null then
    return json_build_object('ok', true, 'nome', c.nome, 'carimbos', total,
      'codigo_indicacao', c.codigo_indicacao, 'foto', c.foto,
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
    'codigo_indicacao', c.codigo_indicacao, 'foto', c.foto,
    'carimbo_tipos', (select coalesce(json_agg(tipo order by criado_em), '[]'::json)
                      from (select tipo, criado_em from carimbos
                            where cliente_id = c.id and tipo in ('corte','indicacao')
                            order by criado_em desc limit 10) s),
    'assinatura', json_build_object(
      'plano', pl.nome, 'barbeiro', ba.nome, 'pode_cortar', pode,
      'motivo', motivo, 'cortes_usados', a.cortes_usados,
      'cortes_mes', pl.cortes_mes, 'fim', a.fim, 'preco', pl.preco,
      'criado_em', a.criado_em,
      'pagamento_status', a.pagamento_status));
end $$;

create or replace function salvar_foto(p_cliente uuid, p_nome text, p_whats text,
                                       p_foto text, p_dispositivo uuid)
returns json language plpgsql security definer set search_path = public as $$
declare c clientes;
begin
  select * into c from clientes where id = p_cliente;
  if c.id is null or c.nome_norm <> trim(normalizar_nome(p_nome))
     or c.whatsapp <> normalizar_whats(p_whats) then
    return json_build_object('ok', false, 'erro', 'dados_incorretos');
  end if;
  if not dispositivo_confiavel(c.id, p_dispositivo) then
    return json_build_object('ok', false, 'erro', 'codigo_necessario');
  end if;
  if p_foto is null or p_foto not like 'data:image/jpeg;base64,%'
     or length(p_foto) > 90000 then
    return json_build_object('ok', false, 'erro', 'foto_invalida');
  end if;
  update clientes set foto = p_foto where id = c.id;
  return json_build_object('ok', true, 'foto', p_foto);
end $$;

create or replace function solicitar_codigo(p_nome text, p_whats text)
returns json language plpgsql security definer set search_path = public as $$
declare c clientes; cod text; b bytea;
begin
  select * into c from clientes where whatsapp = normalizar_whats(p_whats);
  if c.id is null or c.nome_norm <> trim(normalizar_nome(p_nome)) then
    return json_build_object('ok', false, 'erro', 'dados_incorretos');
  end if;
  -- No máximo 1 código novo por minuto (o pendente continua valendo).
  if exists (select 1 from codigos_acesso where cliente_id = c.id
             and not usado and expira_em > now()
             and criado_em > now() - interval '1 minute') then
    return json_build_object('ok', true, 'ja_pedido', true);
  end if;
  update codigos_acesso set usado = true
   where cliente_id = c.id and not usado;
  b := gen_random_bytes(3);
  cod := lpad(((get_byte(b,0) * 65536 + get_byte(b,1) * 256 + get_byte(b,2))
               % 1000000)::text, 6, '0');
  insert into codigos_acesso (cliente_id, codigo, codigo_hash)
  values (c.id, cod, crypt(cod, gen_salt('bf')));
  return json_build_object('ok', true);
end $$;

create or replace function confirmar_codigo(p_nome text, p_whats text, p_codigo text)
returns json language plpgsql security definer set search_path = public as $$
declare c clientes; ca codigos_acesso; t uuid;
begin
  select * into c from clientes where whatsapp = normalizar_whats(p_whats);
  if c.id is null or c.nome_norm <> trim(normalizar_nome(p_nome)) then
    return json_build_object('ok', false, 'erro', 'dados_incorretos');
  end if;
  select * into ca from codigos_acesso
   where cliente_id = c.id and not usado and expira_em > now()
   order by criado_em desc limit 1 for update;
  if ca.id is null then
    return json_build_object('ok', false, 'erro', 'codigo_expirado');
  end if;
  if ca.codigo_hash <> crypt(trim(coalesce(p_codigo, '')), ca.codigo_hash) then
    update codigos_acesso
       set tentativas = tentativas + 1, usado = (tentativas + 1 >= 5)
     where id = ca.id;
    return json_build_object('ok', false, 'erro', 'codigo_incorreto');
  end if;
  update codigos_acesso set usado = true where id = ca.id;
  insert into dispositivos_cliente (cliente_id) values (c.id) returning token into t;
  return json_build_object('ok', true, 'cliente_id', c.id, 'nome', c.nome,
                           'codigo_indicacao', c.codigo_indicacao, 'foto', c.foto,
                           'dispositivo_token', t);
end $$;

create or replace function assinar(p_cliente uuid, p_nome text, p_whats text,
                                   p_plano uuid, p_barbeiro uuid,
                                   p_dispositivo uuid default null)
returns json language plpgsql security definer set search_path = public as $$
declare c clientes; a assinaturas; link text;
begin
  select * into c from clientes where id = p_cliente;
  if c.id is null or c.nome_norm <> trim(normalizar_nome(p_nome))
     or c.whatsapp <> normalizar_whats(p_whats) then
    return json_build_object('ok', false, 'erro', 'dados_incorretos');
  end if;
  if not dispositivo_confiavel(c.id, p_dispositivo) then
    return json_build_object('ok', false, 'erro', 'codigo_necessario');
  end if;
  insert into assinaturas (cliente_id, plano_id, barbeiro_id)
  values (c.id, p_plano, p_barbeiro) returning * into a;
  -- Link de pagamento é o do plano escolhido (cada plano tem o seu valor).
  select pagamento_link into link from planos where id = p_plano;
  return json_build_object('ok', true, 'assinatura_id', a.id,
                           'pagamento_link', coalesce(link, ''),
                           'infinitepay_link', coalesce(link, ''));
end $$;

create or replace function carimbar(p_token uuid, p_cliente uuid, p_avulso boolean default false)
returns json language plpgsql security definer set search_path = public as $$
declare b barbeiros; c clientes; a assinaturas; pl planos; ba barbeiros;
        total int; eh_avulso boolean := true; motivo text := 'sem assinatura';
begin
  b := sessao_barbeiro(p_token);
  if b.id is null then return json_build_object('ok', false, 'erro', 'sessão expirada — entre de novo'); end if;
  select * into c from clientes where id = p_cliente;
  if c.id is null then return json_build_object('ok', false, 'erro', 'dados_incorretos'); end if;
  -- Cartão completo: esta leitura resgata o corte grátis e limpa o cartão.
  select count(*) filter (where tipo in ('corte','indicacao'))
       - 10 * count(*) filter (where tipo = 'resgate')
    into total from carimbos where cliente_id = c.id;
  if total >= 10 then
    insert into carimbos (cliente_id, barbeiro_id, tipo) values (c.id, b.id, 'resgate');
    return json_build_object('ok', true, 'cliente', c.nome, 'foto', c.foto,
      'carimbos', total - 10, 'barbeiro', b.nome,
      'avulso', false, 'premio', true,
      'mensagem', '🎉 Corte grátis resgatado! Cartão limpo — começando de novo.');
  end if;
  a := assinatura_atual(c.id);
  if a.id is not null and a.pagamento_status = 'pago' and a.status = 'ativa' and a.fim > now() then
    select * into pl from planos where id = a.plano_id;
    if a.barbeiro_id <> b.id then
      select * into ba from barbeiros where id = a.barbeiro_id;
      motivo := 'Assinatura feita com ' || ba.nome || ' — pelo plano, só pode cortar com ele';
    elsif pl.cortes_mes is not null and a.cortes_usados >= pl.cortes_mes then
      motivo := 'sem cortes restantes neste mês';
    else
      eh_avulso := false;
      update assinaturas set cortes_usados = cortes_usados + 1 where id = a.id;
    end if;
  elsif a.id is not null then
    motivo := case
      when a.pagamento_status <> 'pago' then 'pagamento pendente'
      else 'assinatura vencida ou pausada' end;
  end if;
  -- Sem plano válido para este corte: carimba como avulso (não mexe em
  -- cortes_usados), mas só depois que o barbeiro confirma na tela.
  if eh_avulso and not coalesce(p_avulso, false) then
    return json_build_object('ok', false, 'erro', 'confirmar_avulso',
      'avulso', true, 'cliente', c.nome, 'motivo', motivo,
      'mensagem', 'Cliente sem plano ativo — carimbar como corte avulso?');
  end if;
  insert into carimbos (cliente_id, barbeiro_id, tipo) values (c.id, b.id, 'corte');
  select count(*) filter (where tipo in ('corte','indicacao'))
       - 10 * count(*) filter (where tipo = 'resgate')
    into total from carimbos where cliente_id = c.id;
  return json_build_object('ok', true, 'cliente', c.nome, 'foto', c.foto,
    'carimbos', total,
    'barbeiro', b.nome, 'avulso', eh_avulso, 'premio', false,
    'mensagem', case when eh_avulso
      then 'Carimbo de corte avulso registrado ✂️'
      else 'Corte do plano carimbado ✂️' end);
end $$;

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
  return json_build_object('ok', true, 'cliente', c.nome, 'foto', c.foto);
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
        'preco', pl.preco, 'criado_em', a.criado_em,
        'fim', a.fim) order by a.criado_em desc), '[]'::json)
      from assinaturas a
      join clientes c on c.id = a.cliente_id
      join planos pl on pl.id = a.plano_id
      join barbeiros ba on ba.id = a.barbeiro_id),
    'clientes', (select coalesce(json_agg(json_build_object(
        'nome', c.nome, 'whatsapp', c.whatsapp, 'foto', c.foto,
        'codigo_pendente', (select ca.codigo from codigos_acesso ca
                          where ca.cliente_id = c.id and not ca.usado
                            and ca.expira_em > now()
                          order by ca.criado_em desc limit 1),
        'carimbos', (select count(*) filter (where tipo in ('corte','indicacao'))
                          - 10 * count(*) filter (where tipo = 'resgate')
                     from carimbos where cliente_id = c.id),
        'historico', coalesce((select json_agg(h order by h->>'barbeiro', h->>'tipo') from (
            select json_build_object('barbeiro', coalesce(bb.nome, '—'),
              'tipo', cb.tipo, 'quantidade', count(*)) as h
            from carimbos cb left join barbeiros bb on bb.id = cb.barbeiro_id
            where cb.cliente_id = c.id
            group by coalesce(bb.nome, '—'), cb.tipo) hs), '[]'::json),
        'ultimo_carimbo', (select max(criado_em) from carimbos where cliente_id = c.id)
        ) order by c.nome), '[]'::json)
      from clientes c));
end $$;

create or replace function buscar_clientes(p_token uuid, p_termo text)
returns json language plpgsql security definer set search_path = public as $$
declare b barbeiros; termo text := trim(normalizar_nome(coalesce(p_termo, '')));
begin
  b := sessao_barbeiro(p_token);
  if b.id is null then
    return json_build_object('ok', false, 'erro', 'sessão expirada — entre de novo');
  end if;
  if length(termo) < 2 then
    return json_build_object('ok', true, 'clientes', '[]'::json);
  end if;
  return json_build_object('ok', true, 'clientes', coalesce((
    select json_agg(x order by x->>'nome') from (
      select json_build_object(
        'cliente_id', c.id,
        'nome', c.nome,
        'whatsapp', c.whatsapp,
        'foto', c.foto,
        'codigo_pendente', (select ca.codigo from codigos_acesso ca
                          where ca.cliente_id = c.id and not ca.usado
                            and ca.expira_em > now()
                          order by ca.criado_em desc limit 1),
        'carimbos', (select count(*) filter (where tipo in ('corte','indicacao'))
                          - 10 * count(*) filter (where tipo = 'resgate')
                     from carimbos where cliente_id = c.id),
        'historico', coalesce((select json_agg(h order by h->>'criado_em' desc) from (
            select json_build_object('tipo', cb.tipo,
              'barbeiro', coalesce(bb.nome, '—'), 'criado_em', cb.criado_em) as h
            from carimbos cb left join barbeiros bb on bb.id = cb.barbeiro_id
            where cb.cliente_id = c.id order by cb.criado_em desc limit 3) hs), '[]'::json),
        'assinatura', case when a.id is null then null else json_build_object(
          'plano', pl.nome,
          'barbeiro', ba.nome,
          'pode_cortar', (a.pagamento_status = 'pago' and a.status = 'ativa'
                          and a.fim > now()
                          and (pl.cortes_mes is null or a.cortes_usados < pl.cortes_mes)),
          'pode_cortar_comigo', (a.pagamento_status = 'pago' and a.status = 'ativa'
                          and a.fim > now() and a.barbeiro_id = b.id
                          and (pl.cortes_mes is null or a.cortes_usados < pl.cortes_mes)),
          'motivo', case
            when a.pagamento_status <> 'pago' then 'pagamento pendente'
            when a.status <> 'ativa' or a.fim <= now() then 'assinatura vencida ou pausada'
            when pl.cortes_mes is not null and a.cortes_usados >= pl.cortes_mes
              then 'sem cortes restantes neste mês'
            when a.barbeiro_id <> b.id
              then 'Assinatura feita com ' || ba.nome || ' — só pode cortar com ele'
            else '' end,
          'cortes_usados', a.cortes_usados,
          'cortes_mes', pl.cortes_mes,
          'cortes_restantes', case when pl.cortes_mes is null then null
                                   else greatest(pl.cortes_mes - a.cortes_usados, 0) end,
          'fim', a.fim
        ) end
      ) as x
      from clientes c
      left join lateral (select * from assinatura_atual(c.id)) a on true
      left join planos pl on pl.id = a.plano_id
      left join barbeiros ba on ba.id = a.barbeiro_id
      where c.nome_norm like '%' || termo || '%'
      order by c.nome
      limit 20
    ) s), '[]'::json));
end $$;

grant execute on function
  cadastrar_cliente(text, text, text, uuid), meu_cartao(uuid, text, text, uuid),
  salvar_foto(uuid, text, text, text, uuid),
  solicitar_codigo(text, text), confirmar_codigo(text, text, text),
  assinar(uuid, text, text, uuid, uuid, uuid),
  carimbar(uuid, uuid, boolean),
  bonus_indicacao_manual(uuid, text, text),
  chefe_listar(uuid), buscar_clientes(uuid, text)
to anon, authenticated;
