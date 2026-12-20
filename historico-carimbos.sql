-- Barbearia TW — histórico de carimbos: quem carimbou cada carimbo
-- Cole no SQL Editor do Supabase e RUN (ou execute via pg_net do raw).
-- chefe_listar traz os carimbos de cada cliente somados por barbeiro
-- (historico: [{barbeiro, tipo, quantidade}], todos os carimbos) e
-- buscar_clientes os últimos 3, com tipo, barbeiro e data/hora.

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
        'nome', c.nome, 'whatsapp', c.whatsapp,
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

grant execute on function chefe_listar(uuid) to anon, authenticated;
grant execute on function buscar_clientes(uuid, text) to anon, authenticated;
