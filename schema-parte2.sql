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
