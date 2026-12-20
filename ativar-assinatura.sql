-- Barbearia TW - ativar assinatura / ativa não é cancelada ao assinar de novo
-- Problema: cliente já ativo assinava outro plano, assinar() cancelava a
-- ativa e a nova pendente sumia em 30 min sem comprovante: painel ficava
-- Ativos 0 / Pendentes 0. Agora a pendente coexiste com a ativa; ao
-- confirmar o pagamento (ou ativar no painel), a antiga é cancelada.

-- 1 cliente = no máximo 1 assinatura ATIVA (pendente pode coexistir).
drop index if exists assinaturas_uma_por_cliente;
create unique index assinaturas_uma_por_cliente
  on assinaturas (cliente_id) where status = 'ativa';

-- Assinatura "atual" = ativa válida primeiro (barbeiro/carimbo enxergam a
-- ativa mesmo com pendente nova); sem ativa, a mais recente.
create or replace function assinatura_atual(p_cliente uuid) returns assinaturas
language sql security definer set search_path = public as $$
  select * from assinaturas where cliente_id = p_cliente
  order by (status = 'ativa' and pagamento_status = 'pago' and fim > now()) desc,
           criado_em desc
  limit 1
$$;

-- Assinar cancela só pendentes anteriores, NUNCA a ativa.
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
    return codigo_necessario_json(c);
  end if;
  update assinaturas set status = 'cancelada'
  where cliente_id = c.id and status = 'pendente';
  insert into assinaturas (cliente_id, plano_id, barbeiro_id)
  values (c.id, p_plano, p_barbeiro) returning * into a;
  select pagamento_link into link from planos where id = p_plano;
  return json_build_object('ok', true, 'assinatura_id', a.id,
                           'pagamento_link', coalesce(link, ''),
                           'infinitepay_link', coalesce(link, ''));
end $$;

-- Confirmar pagamento: ativa esta e cancela as outras ativa/pendente do
-- cliente (troca de plano só vale depois de pago). Cortes usados mantidos.
create or replace function confirmar_pagamento(p_assinatura uuid) returns json
language plpgsql security definer set search_path = public as $$
declare a assinaturas;
begin
  select * into a from assinaturas where id = p_assinatura;
  if a.id is null then return json_build_object('ok', false); end if;
  update assinaturas set status = 'cancelada'
   where cliente_id = a.cliente_id and id <> a.id
     and status in ('ativa', 'pendente');
  update assinaturas
     set pagamento_status = 'pago', status = 'ativa',
         inicio = coalesce(inicio, now()),
         fim = case when fim is null or fim <= now()
                    then now() + interval '1 month' else fim end
   where id = a.id returning * into a;
  perform creditar_indicacao(a.cliente_id);
  return json_build_object('ok', true);
end $$;
revoke all on function confirmar_pagamento(uuid) from public, anon, authenticated;

-- Chefe ativa/reativa uma assinatura na mão (ex.: pagou e a pendente
-- sumiu do painel): status ativa, pago, validade +1 mês se vencida/sem
-- fim, cortes usados mantidos, outras ativa/pendente canceladas.
create or replace function chefe_ativar_assinatura(p_token uuid, p_assinatura uuid)
returns json language plpgsql security definer set search_path = public as $$
declare b barbeiros;
begin
  b := sessao_barbeiro(p_token);
  if b.id is null or not b.chefe then
    return json_build_object('ok', false, 'erro', 'só o chefe');
  end if;
  return confirmar_pagamento(p_assinatura);
end $$;

create or replace function meu_cartao(p_cliente uuid, p_nome text, p_whats text,
                                       p_dispositivo uuid default null)
returns json language plpgsql security definer set search_path = public as $$
declare c clientes; a assinaturas; pl planos; ba barbeiros; pend json;
        total int; pode boolean; motivo text;
begin
  select * into c from clientes where id = p_cliente;
  if c.id is null
     or c.nome_norm <> trim(normalizar_nome(p_nome))
     or c.whatsapp <> normalizar_whats(p_whats) then
    return json_build_object('ok', false, 'erro', 'dados_incorretos');
  end if;
  if not dispositivo_confiavel(c.id, p_dispositivo) then
    return codigo_necessario_json(c);
  end if;
  select count(*) filter (where tipo in ('corte','indicacao'))
       - 10 * count(*) filter (where tipo = 'resgate')
    into total from carimbos where cliente_id = c.id;
  a := assinatura_atual(c.id);
  -- Pendente nova (troca de plano) coexiste com a ativa: botão de
  -- comprovante continua aparecendo mesmo com o cartão verde.
  select json_build_object('plano', p2.nome, 'preco', p2.preco,
           'comprovante_enviado', a2.comprovante_enviado) into pend
    from assinaturas a2 join planos p2 on p2.id = a2.plano_id
   where a2.cliente_id = c.id and a2.status = 'pendente'
     and a2.pagamento_status <> 'pago' and (a.id is null or a2.id <> a.id)
   order by a2.criado_em desc limit 1;
  if a.id is null then
    return json_build_object('ok', true, 'nome', c.nome, 'carimbos', total,
      'codigo_indicacao', c.codigo_indicacao, 'foto', c.foto,
      'email', c.email, 'email_mascarado', mascarar_email(c.email),
      'carimbo_tipos', (select coalesce(json_agg(tipo order by criado_em), '[]'::json)
                        from (select tipo, criado_em from carimbos
                              where cliente_id = c.id and tipo in ('corte','indicacao')
                              order by criado_em desc limit 10) s),
      'assinatura', null, 'pendente', pend);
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
    'email', c.email, 'email_mascarado', mascarar_email(c.email),
    'carimbo_tipos', (select coalesce(json_agg(tipo order by criado_em), '[]'::json)
                      from (select tipo, criado_em from carimbos
                            where cliente_id = c.id and tipo in ('corte','indicacao')
                            order by criado_em desc limit 10) s),
    'assinatura', json_build_object(
      'plano', pl.nome, 'barbeiro', ba.nome, 'pode_cortar', pode,
      'motivo', motivo, 'cortes_usados', a.cortes_usados,
      'cortes_mes', pl.cortes_mes, 'fim', a.fim, 'preco', pl.preco,
      'criado_em', a.criado_em,
      'pagamento_status', a.pagamento_status), 'pendente', pend);
end $$;

create or replace function cliente_enviar_comprovante(p_cliente uuid, p_nome text, p_whats text, p_dispositivo uuid)
returns json language plpgsql security definer set search_path = public as $$
declare c clientes;
begin
  select * into c from clientes where id = p_cliente and whatsapp = normalizar_whats(p_whats);
  if c.id is null or c.nome_norm <> trim(normalizar_nome(p_nome)) then
    return json_build_object('ok', false, 'erro', 'dados_incorretos');
  end if;
  if not dispositivo_confiavel(c.id, p_dispositivo) then
    return json_build_object('ok', false, 'erro', 'codigo_necessario');
  end if;
  update assinaturas set comprovante_enviado = true
   where cliente_id = c.id and status = 'pendente' and pagamento_status <> 'pago';
  if not found then
    -- Pagou/mandou comprovante depois dos 30 min: revive a cancelada
    -- automática, se não houver outra pendente (ativa pode coexistir).
    update assinaturas set status = 'pendente', comprovante_enviado = true
     where id = (select id from assinaturas
                  where cliente_id = c.id and status = 'cancelada'
                    and not comprovante_enviado and pagamento_status <> 'pago'
                  order by criado_em desc limit 1)
       and not exists (select 1 from assinaturas
                        where cliente_id = c.id and status = 'pendente');
  end if;
  return json_build_object('ok', true);
end $$;

create or replace function chefe_listar(p_token uuid) returns json
language plpgsql security definer set search_path = public as $$
declare b barbeiros;
begin
  b := sessao_barbeiro(p_token);
  if b.id is null or not b.chefe then return json_build_object('ok', false, 'erro', 'só o chefe'); end if;
  -- Pendente sem comprovante há mais de 30 min some do painel (cancela).
  update assinaturas set status = 'cancelada'
   where status = 'pendente' and not comprovante_enviado
     and pagamento_status <> 'pago'
     and criado_em < now() - interval '30 minutes';
  return json_build_object('ok', true,
    'assinaturas', (select coalesce(json_agg(json_build_object(
        'id', a.id, 'cliente', c.nome, 'whatsapp', c.whatsapp, 'plano', pl.nome,
        'barbeiro', ba.nome, 'status', a.status,
        'pagamento_status', a.pagamento_status, 'cortes_usados', a.cortes_usados,
        'preco', pl.preco, 'criado_em', a.criado_em, 'comprovante_enviado', a.comprovante_enviado,
        'fim', a.fim) order by a.criado_em desc), '[]'::json)
      from assinaturas a
      join clientes c on c.id = a.cliente_id
      join planos pl on pl.id = a.plano_id
      join barbeiros ba on ba.id = a.barbeiro_id
      where not (a.status = 'pendente' and not a.comprovante_enviado
                         and a.criado_em < now() - interval '30 minutes')),
    'clientes', (select coalesce(json_agg(json_build_object(
        'cliente_id', c.id,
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
        'ultimo_carimbo', (select max(criado_em) from carimbos where cliente_id = c.id),
        'email', c.email,
        'assinatura', case when a.id is null then null else json_build_object(
          'id', a.id, 'plano', pl.nome, 'barbeiro', ba.nome, 'preco', pl.preco,
          'status', a.status, 'pagamento_status', a.pagamento_status,
          'cortes_usados', a.cortes_usados, 'cortes_mes', pl.cortes_mes,
          'inicio', a.inicio, 'fim', a.fim,
          'comprovante_enviado', a.comprovante_enviado) end
        ) order by c.nome), '[]'::json)
      from clientes c
      left join lateral (select * from assinatura_atual(c.id)) a on true
      left join planos pl on pl.id = a.plano_id
      left join barbeiros ba on ba.id = a.barbeiro_id));
end $$;

grant execute on function assinar(uuid, text, text, uuid, uuid, uuid),
  meu_cartao(uuid, text, text, uuid),
  cliente_enviar_comprovante(uuid, text, text, uuid),
  chefe_listar(uuid), chefe_ativar_assinatura(uuid, uuid)
to anon, authenticated;
