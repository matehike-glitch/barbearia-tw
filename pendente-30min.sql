-- Barbearia TW - pendente aparece no painel, mas some em 30 min sem comprovante
-- Quem clicou em assinar aparece na aba Pendentes; se em ~30 minutos não
-- confirmar o pagamento/mandar o comprovante, a assinatura pendente é
-- cancelada automaticamente e sai do painel (contagem e soma inclusas).
-- Com comprovante enviado, fica visível até o chefe conferir.
alter table assinaturas add column if not exists comprovante_enviado boolean not null default false;

-- Cliente tocou "Já paguei — enviar comprovante": a pendente fica no painel
-- até o chefe conferir (não some nos 30 min). Se mandar depois dos 30 min,
-- revive a cancelada automática quando não há outra ativa/pendente.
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
    -- automática, se não houver outra assinatura ativa/pendente.
    update assinaturas set status = 'pendente', comprovante_enviado = true
     where id = (select id from assinaturas
                  where cliente_id = c.id and status = 'cancelada'
                    and not comprovante_enviado and pagamento_status <> 'pago'
                  order by criado_em desc limit 1)
       and not exists (select 1 from assinaturas
                        where cliente_id = c.id and status in ('ativa','pendente'));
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
        'ultimo_carimbo', (select max(criado_em) from carimbos where cliente_id = c.id)
        ) order by c.nome), '[]'::json)
      from clientes c));
end $$;

grant execute on function cliente_enviar_comprovante(uuid, text, text, uuid), chefe_listar(uuid) to anon, authenticated;
