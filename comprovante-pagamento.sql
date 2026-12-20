-- Barbearia TW — comprovante de pagamento: painel mostra valor/data a conferir
-- e o cartão do cliente mostra o valor do plano. Cole no SQL Editor e RUN.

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
      'cortes_mes', pl.cortes_mes, 'fim', a.fim, 'preco', pl.preco,
      'criado_em', a.criado_em,
      'pagamento_status', a.pagamento_status));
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
        'nome', c.nome, 'whatsapp', c.whatsapp,
        'carimbos', (select count(*) filter (where tipo in ('corte','indicacao'))
                          - 10 * count(*) filter (where tipo = 'resgate')
                     from carimbos where cliente_id = c.id),
        'ultimo_carimbo', (select max(criado_em) from carimbos where cliente_id = c.id)
        ) order by c.nome), '[]'::json)
      from clientes c));
end $$;

grant execute on function meu_cartao(uuid, text, text) to anon, authenticated;
grant execute on function chefe_listar(uuid) to anon, authenticated;
