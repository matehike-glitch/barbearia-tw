-- Barbearia TW - DEDUPE: 1 cliente = 1 assinatura (ativa ou pendente)
-- Testes geraram 3 assinaturas ativas para a mesma pessoa.
-- Mantém UMA ativa por cliente: pago primeiro, maior cortes_usados, mais antiga.
-- Pendente: mantém a mais nova; se já tem ativa, cancela as pendentes.
-- Depois, assinar() cancela a anterior (troca de plano substitui, nunca acumula)
-- e um índice único parcial impede duplicar de novo.

-- 1) Ativas duplicadas -> cancela as excedentes
with ranked as (
  select id,
         row_number() over (
           partition by cliente_id
           order by (pagamento_status = 'pago') desc,
                    cortes_usados desc,
                    criado_em asc
         ) as rn
  from assinaturas
  where status = 'ativa'
)
update assinaturas a set status = 'cancelada'
from ranked r
where a.id = r.id and r.rn > 1;

-- 2) Pendente de quem já tem ativa -> cancela (ativa manda)
update assinaturas p set status = 'cancelada'
where p.status = 'pendente'
  and exists (select 1 from assinaturas a
              where a.cliente_id = p.cliente_id and a.status = 'ativa');

-- 3) Pendentes duplicadas -> mantém a mais nova
with ranked as (
  select id,
         row_number() over (
           partition by cliente_id
           order by criado_em desc
         ) as rn
  from assinaturas
  where status = 'pendente'
)
update assinaturas a set status = 'cancelada'
from ranked r
where a.id = r.id and r.rn > 1;

-- 4) Trava no banco: nunca mais 2 ativas/pendentes para o mesmo cliente
create unique index if not exists assinaturas_uma_por_cliente
  on assinaturas (cliente_id)
  where status in ('ativa', 'pendente');

-- 5) assinar(): nova assinatura SUBSTITUI a anterior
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
  -- Troca de plano substitui: cancela ativa/pendente anterior, nunca acumula.
  update assinaturas set status = 'cancelada'
  where cliente_id = c.id and status in ('ativa', 'pendente');
  insert into assinaturas (cliente_id, plano_id, barbeiro_id)
  values (c.id, p_plano, p_barbeiro) returning * into a;
  -- Link de pagamento é o do plano escolhido (cada plano tem o seu valor).
  select pagamento_link into link from planos where id = p_plano;
  return json_build_object('ok', true, 'assinatura_id', a.id,
                           'pagamento_link', coalesce(link, ''),
                           'infinitepay_link', coalesce(link, ''));
end $$;

grant execute on function assinar(uuid, text, text, uuid, uuid, uuid)
to anon, authenticated;
