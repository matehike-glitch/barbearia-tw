-- Barbearia TW — comprovante cai no WhatsApp do barbeiro escolhido.
-- Rodar no SQL Editor do Supabase (ou via pg_net a partir do GitHub).
-- Sem WhatsApp cadastrado no barbeiro, o app usa o número da barbearia.

alter table barbeiros add column if not exists whatsapp text;

create or replace function listar_barbeiros() returns json
language sql security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object('id', id, 'nome', nome, 'chefe', chefe,
                                             'whatsapp', whatsapp)
                           order by chefe desc, nome), '[]'::json)
  from barbeiros where ativo
$$;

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
           'barbeiro', b2.nome, 'barbeiro_whatsapp', b2.whatsapp,
           'comprovante_enviado', a2.comprovante_enviado) into pend
    from assinaturas a2 join planos p2 on p2.id = a2.plano_id
    join barbeiros b2 on b2.id = a2.barbeiro_id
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
      'plano', pl.nome, 'barbeiro', ba.nome,
      'barbeiro_whatsapp', ba.whatsapp, 'pode_cortar', pode,
      'motivo', motivo, 'cortes_usados', a.cortes_usados,
      'cortes_mes', pl.cortes_mes, 'fim', a.fim, 'preco', pl.preco,
      'criado_em', a.criado_em,
      'pagamento_status', a.pagamento_status), 'pendente', pend);
end $$;

create or replace function assinar(p_cliente uuid, p_nome text, p_whats text,
                                   p_plano uuid, p_barbeiro uuid,
                                   p_dispositivo uuid default null)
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
  -- Cancela só pendentes anteriores, NUNCA a ativa: a nova pendente
  -- coexiste e só substitui a ativa após o pagamento confirmado.
  update assinaturas set status = 'cancelada'
  where cliente_id = c.id and status = 'pendente';
  insert into assinaturas (cliente_id, plano_id, barbeiro_id)
  values (c.id, p_plano, p_barbeiro) returning * into a;
  -- Link de pagamento é o do plano escolhido (cada plano tem o seu valor).
  select pagamento_link into link from planos where id = p_plano;
  select * into ba from barbeiros where id = p_barbeiro;
  return json_build_object('ok', true, 'assinatura_id', a.id,
                           'barbeiro', ba.nome,
                           'barbeiro_whatsapp', ba.whatsapp,
                           'pagamento_link', coalesce(link, ''),
                           'infinitepay_link', coalesce(link, ''));
end $$;

-- WhatsApp do barbeiro (opcional): comprovante do assinante cai nele.
-- p_whatsapp com default mantém compatível a chamada antiga (3 args).
drop function if exists chefe_cadastrar_barbeiro(uuid, text, text);
create or replace function chefe_cadastrar_barbeiro(p_token uuid, p_nome text, p_pin text,
                                                    p_whatsapp text default null)
returns json language plpgsql security definer set search_path = public as $$
declare b barbeiros; n int; w text := normalizar_whats(p_whatsapp);
begin
  b := sessao_barbeiro(p_token);
  if b.id is null or not b.chefe then return json_build_object('ok', false, 'erro', 'só o chefe'); end if;
  if p_pin !~ '^\d{4}$' then return json_build_object('ok', false, 'erro', 'PIN precisa ter 4 dígitos'); end if;
  if w <> '' and length(w) not between 10 and 11 then
    return json_build_object('ok', false, 'erro', 'WhatsApp inválido — confira DDD + número');
  end if;
  select count(*) into n from barbeiros where ativo and not chefe;
  if n >= 10 then return json_build_object('ok', false, 'erro', 'limite de 10 barbeiros funcionários'); end if;
  if exists (select 1 from barbeiros where ativo and pin_hash = crypt(p_pin, pin_hash)) then
    return json_build_object('ok', false, 'erro', 'esse PIN já está em uso');
  end if;
  insert into barbeiros (nome, pin_hash, whatsapp)
  values (trim(p_nome), crypt(p_pin, gen_salt('bf')), nullif(w, ''));
  return json_build_object('ok', true);
end $$;

-- Chefe cadastra/altera o WhatsApp de um barbeiro (inclusive o dele).
-- Vazio limpa (comprovante volta para o número da barbearia).
create or replace function chefe_salvar_whatsapp_barbeiro(p_token uuid, p_barbeiro uuid,
                                                          p_whatsapp text)
returns json language plpgsql security definer set search_path = public as $$
declare b barbeiros; w text := normalizar_whats(p_whatsapp);
begin
  b := sessao_barbeiro(p_token);
  if b.id is null or not b.chefe then return json_build_object('ok', false, 'erro', 'só o chefe'); end if;
  if w <> '' and length(w) not between 10 and 11 then
    return json_build_object('ok', false, 'erro', 'WhatsApp inválido — confira DDD + número');
  end if;
  update barbeiros set whatsapp = nullif(w, '') where id = p_barbeiro;
  if not found then return json_build_object('ok', false, 'erro', 'barbeiro não encontrado'); end if;
  return json_build_object('ok', true, 'whatsapp', nullif(w, ''));
end $$;

grant execute on function
  listar_barbeiros(), meu_cartao(uuid, text, text, uuid),
  assinar(uuid, text, text, uuid, uuid, uuid),
  chefe_cadastrar_barbeiro(uuid, text, text, text),
  chefe_salvar_whatsapp_barbeiro(uuid, uuid, text)
to anon, authenticated;
