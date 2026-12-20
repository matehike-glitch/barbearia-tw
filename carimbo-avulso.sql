-- Barbearia TW — carimbo de corte avulso (cliente sem plano também carimba)
-- Cole no SQL Editor do Supabase e RUN.
-- Corte do plano: assinatura paga/ativa, com cortes restantes e com o
-- barbeiro da assinatura -> carimba e soma 1 em cortes_usados.
-- Sem plano válido (sem assinatura, pendente, vencida, sem cortes ou plano
-- de outro barbeiro): carimba como avulso, sem mexer em cortes_usados,
-- depois que o barbeiro confirma na tela (p_avulso = true).

drop function if exists carimbar_manual(uuid, text, text);
drop function if exists carimbar(uuid, uuid);

create or replace function carimbar(p_token uuid, p_cliente uuid, p_avulso boolean default false)
returns json language plpgsql security definer set search_path = public as $$
declare b barbeiros; c clientes; a assinaturas; pl planos; ba barbeiros;
        total int; eh_avulso boolean := true; motivo text := 'sem assinatura';
begin
  b := sessao_barbeiro(p_token);
  if b.id is null then return json_build_object('ok', false, 'erro', 'sessão expirada — entre de novo'); end if;
  select * into c from clientes where id = p_cliente;
  if c.id is null then return json_build_object('ok', false, 'erro', 'dados_incorretos'); end if;
  a := assinatura_atual(c.id);
  if a.id is not null and a.pagamento_status = 'pago' and a.status = 'ativa' and a.fim > now() then
    select * into pl from planos where id = a.plano_id;
    if a.barbeiro_id <> b.id then
      select * into ba from barbeiros where id = a.barbeiro_id;
      motivo := 'Assinatura feita com ' || ba.nome || ' — pelo plano, só pode cortar com ele';
    elsif pl.cortes_mes is not null and a.cortes_usados >= pl.cortes_mes then
      motivo := 'sem cortes restantes neste mês';
    else
      eh_avulso := false;
      update assinaturas set cortes_usados = cortes_usados + 1 where id = a.id;
    end if;
  elsif a.id is not null then
    motivo := case
      when a.pagamento_status <> 'pago' then 'pagamento pendente'
      else 'assinatura vencida ou pausada' end;
  end if;
  -- Sem plano válido para este corte: carimba como avulso (não mexe em
  -- cortes_usados), mas só depois que o barbeiro confirma na tela.
  if eh_avulso and not coalesce(p_avulso, false) then
    return json_build_object('ok', false, 'erro', 'confirmar_avulso',
      'avulso', true, 'cliente', c.nome, 'motivo', motivo,
      'mensagem', 'Cliente sem plano ativo — carimbar como corte avulso?');
  end if;
  insert into carimbos (cliente_id, barbeiro_id, tipo) values (c.id, b.id, 'corte');
  select count(*) filter (where tipo in ('corte','indicacao'))
       - 10 * count(*) filter (where tipo = 'resgate')
    into total from carimbos where cliente_id = c.id;
  return json_build_object('ok', true, 'cliente', c.nome, 'carimbos', total,
    'barbeiro', b.nome, 'avulso', eh_avulso,
    'mensagem', case when eh_avulso
      then 'Carimbo de corte avulso registrado ✂️'
      else 'Corte do plano carimbado ✂️' end);
end $$;

create or replace function carimbar_manual(p_token uuid, p_nome text, p_whats text,
                                           p_avulso boolean default false)
returns json language plpgsql security definer set search_path = public as $$
declare c clientes;
begin
  select * into c from clientes where whatsapp = normalizar_whats(p_whats);
  if c.id is null or c.nome_norm <> trim(normalizar_nome(p_nome)) then
    return json_build_object('ok', false, 'erro', 'dados_incorretos');
  end if;
  return carimbar(p_token, c.id, p_avulso);
end $$;

grant execute on function carimbar(uuid, uuid, boolean) to anon, authenticated;
grant execute on function carimbar_manual(uuid, text, text, boolean) to anon, authenticated;
