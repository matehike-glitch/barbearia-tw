-- Barbearia TW - cadastrados: cartão ao clicar no nome + apagar cadastro
-- chefe_listar passa a trazer, em cada cliente, o resumo da assinatura
-- (plano/barbeiro/status/validade) para o cartão no painel.
-- chefe_apagar_cliente: só o chefe apaga a pessoa e tudo dela.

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
          'plano', pl.nome, 'barbeiro', ba.nome, 'preco', pl.preco,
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

-- Apagar cadastro: só o chefe. Remove a pessoa e tudo dela (cartão,
-- carimbos, assinatura, indicações, celulares de confiança e códigos).
-- Filhos apagados explicitamente, mesmo com on delete cascade nas FKs.
create or replace function chefe_apagar_cliente(p_token uuid, p_cliente uuid)
returns json language plpgsql security definer set search_path = public as $$
declare b barbeiros; c clientes;
begin
  b := sessao_barbeiro(p_token);
  if b.id is null or not b.chefe then
    return json_build_object('ok', false, 'erro', 'só o chefe');
  end if;
  select * into c from clientes where id = p_cliente;
  if c.id is null then
    return json_build_object('ok', false, 'erro', 'cliente não encontrado');
  end if;
  delete from codigos_acesso where cliente_id = c.id;
  delete from dispositivos_cliente where cliente_id = c.id;
  delete from carimbos where cliente_id = c.id;
  delete from assinaturas where cliente_id = c.id;
  delete from indicacoes where indicador_id = c.id or indicado_id = c.id;
  delete from clientes where id = c.id;
  return json_build_object('ok', true, 'nome', c.nome);
end $$;

grant execute on function chefe_listar(uuid), chefe_apagar_cliente(uuid, uuid)
to anon, authenticated;
