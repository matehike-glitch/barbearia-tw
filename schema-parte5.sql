create policy "config publica" on config for select using (true);
drop policy if exists "planos publicos" on planos;
create policy "planos publicos" on planos for select using (ativo);
grant execute on function
  login_barbeiro(uuid, text), listar_barbeiros(),
  cadastrar_cliente(text, text, text), meu_cartao(uuid, text, text),
  assinar(uuid, text, text, uuid, uuid),
  carimbar(uuid, uuid), carimbar_manual(uuid, text, text),
  bonus_indicacao_manual(uuid, text, text), resgatar_premio(uuid, uuid),
  chefe_confirmar_pagamento(uuid, uuid), chefe_salvar_config(uuid, jsonb),
  chefe_salvar_plano(uuid, uuid, numeric, text),
  chefe_cadastrar_barbeiro(uuid, text, text),
  chefe_desativar_barbeiro(uuid, uuid), chefe_listar(uuid)
to anon, authenticated;
