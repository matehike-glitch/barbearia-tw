-- Termos da assinatura: aceite obrigatório ao assinar.
-- Cliente marca "Li e aceito os termos da assinatura" no app;
-- assinar() recusa sem aceite e grava quando aceitou.
alter table assinaturas add column if not exists termos_aceitos_em timestamptz;

-- Remove a assinatura antiga da função para não criar overload ambíguo.
drop function if exists assinar(uuid, text, text, uuid, uuid, uuid);

create or replace function assinar(p_cliente uuid, p_nome text, p_whats text,
                                   p_plano uuid, p_barbeiro uuid,
                                   p_dispositivo uuid default null,
                                   p_termos boolean default false)
returns json language plpgsql security definer set search_path = public as $$
declare c clientes; a assinaturas; ba barbeiros; link text;
begin
  select * into c from clientes where id = p_cliente;
  if c.id is null or c.nome_norm <> trim(normalizar_nome(p_nome))
     or c.whatsapp <> normalizar_whats(p_whats) then
    return json_build_object('ok', false, 'erro', 'dados_incorretos');
  end if;
  if not dispositivo_confiavel(c.id, p_dispositivo) then
    return codigo_necessario_json(c);
  end if;
  if not coalesce(p_termos, false) then
    return json_build_object('ok', false, 'erro', 'termos_nao_aceitos');
  end if;
  -- Cancela só pendentes anteriores, NUNCA a ativa: a nova pendente
  -- coexiste e só substitui a ativa após o pagamento confirmado.
  update assinaturas set status = 'cancelada'
  where cliente_id = c.id and status = 'pendente';
  insert into assinaturas (cliente_id, plano_id, barbeiro_id, termos_aceitos_em)
  values (c.id, p_plano, p_barbeiro, now()) returning * into a;
  -- Link de pagamento é o do plano escolhido (cada plano tem o seu valor).
  select pagamento_link into link from planos where id = p_plano;
  select * into ba from barbeiros where id = p_barbeiro;
  return json_build_object('ok', true, 'assinatura_id', a.id,
                           'barbeiro', ba.nome,
                           'barbeiro_whatsapp', ba.whatsapp,
                           'pagamento_link', coalesce(link, ''),
                           'infinitepay_link', coalesce(link, ''));
end $$;

grant execute on function assinar(uuid, text, text, uuid, uuid, uuid, boolean)
  to anon, authenticated;
