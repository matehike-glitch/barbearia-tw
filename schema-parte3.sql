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
