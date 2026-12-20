-- Barbearia TW — código automático no e-mail (Supabase Auth OTP)
-- Cole no SQL Editor do Supabase e RUN (ou execute via pg_net do raw).
-- Cliente novo cadastra o e-mail; celular novo recebe o código de
-- 6 dígitos direto no e-mail. Sem e-mail no cadastro, continua o
-- código reserva pelo barbeiro no WhatsApp (solicitar/confirmar_codigo).
--
-- ANTES de valer para cliente de verdade, no painel do Supabase:
-- 1) Authentication > Emails > Templates: em "Magic link or OTP" E em
--    "Confirm sign up", trocar o link por {{ .Token }} (código de 6 dígitos).
-- 2) O envio embutido do Supabase só manda para a equipe do projeto
--    (2 e-mails/hora). Para cliente receber, ligar SMTP próprio gratuito
--    (ex.: Resend/Brevo) em Authentication > Emails > SMTP Settings.

alter table clientes add column if not exists email text;

-- Assinatura antiga sai para não dar ambiguidade no PostgREST.
drop function if exists cadastrar_cliente(text, text, text, uuid);


create or replace function email_valido(p_email text)
returns boolean language sql immutable set search_path = public as $$
  select p_email is not null
     and length(trim(p_email)) between 5 and 254
     and lower(trim(p_email)) ~ '^[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}$'
$$;

revoke all on function email_valido(text) from public, anon, authenticated;

create or replace function mascarar_email(p_email text)
returns text language sql immutable set search_path = public as $$
  select case when p_email is null or position('@' in p_email) = 0 then null
    else left(split_part(p_email, '@', 1), 1) || '***@' || split_part(p_email, '@', 2)
  end
$$;

revoke all on function mascarar_email(text) from public, anon, authenticated;

create or replace function codigo_necessario_json(c clientes)
returns json language sql security definer set search_path = public as $$
  select json_build_object('ok', false, 'erro', 'codigo_necessario',
    'nome', c.nome, 'tem_email', c.email is not null,
    'email', c.email, 'email_mascarado', mascarar_email(c.email))
$$;

revoke all on function codigo_necessario_json(clientes) from public, anon, authenticated;

create or replace function cadastrar_cliente(p_nome text, p_whats text,
  p_indicacao text default null, p_dispositivo uuid default null,
  p_email text default null)
returns json language plpgsql security definer set search_path = public as $$
declare c clientes; ind clientes; w text := normalizar_whats(p_whats); t uuid;
        em text := nullif(lower(trim(coalesce(p_email, ''))), '');
begin
  if length(w) < 10 or length(trim(p_nome)) < 2 then
    return json_build_object('ok', false, 'erro', 'dados_incorretos');
  end if;
  select * into c from clientes where whatsapp = w;
  if c.id is not null then
    if c.nome_norm <> trim(normalizar_nome(p_nome)) then
      return json_build_object('ok', false, 'erro', 'dados_incorretos');
    end if;
    -- Cliente que já existe: só abre em celular de confiança.
    if not dispositivo_confiavel(c.id, p_dispositivo) then
      return codigo_necessario_json(c);
    end if;
    -- Celular de confiança e ainda sem e-mail: aproveita o digitado.
    if c.email is null and email_valido(em) then
      update clientes set email = em where id = c.id returning * into c;
    end if;
    return json_build_object('ok', true, 'cliente_id', c.id, 'nome', c.nome,
                             'codigo_indicacao', c.codigo_indicacao, 'foto', c.foto,
                             'email', c.email,
                             'email_mascarado', mascarar_email(c.email),
                             'dispositivo_token', p_dispositivo);
  end if;
  -- Cliente novo precisa de e-mail: é para onde vai o código automático.
  if em is null then
    return json_build_object('ok', false, 'erro', 'email_necessario');
  end if;
  if not email_valido(em) then
    return json_build_object('ok', false, 'erro', 'email_invalido');
  end if;
  insert into clientes (nome, nome_norm, whatsapp, codigo_indicacao, email)
  values (trim(p_nome), trim(normalizar_nome(p_nome)), w,
          'TW-' || upper(substr(md5(random()::text || w), 1, 6)), em)
  returning * into c;
  -- Primeiro celular do cliente novo já entra como de confiança.
  insert into dispositivos_cliente (cliente_id) values (c.id) returning token into t;
  if p_indicacao is not null and p_indicacao <> '' then
    select * into ind from clientes where codigo_indicacao = upper(trim(p_indicacao));
    if ind.id is not null and ind.id <> c.id then
      insert into indicacoes (indicador_id, indicado_id) values (ind.id, c.id)
      on conflict (indicado_id) do nothing;
    end if;
  end if;
  return json_build_object('ok', true, 'cliente_id', c.id, 'nome', c.nome,
                           'codigo_indicacao', c.codigo_indicacao, 'foto', c.foto,
                           'email', c.email,
                           'email_mascarado', mascarar_email(c.email),
                           'dispositivo_token', t);
end $$;

create or replace function meu_cartao(p_cliente uuid, p_nome text, p_whats text,
                                       p_dispositivo uuid default null)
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
  if not dispositivo_confiavel(c.id, p_dispositivo) then
    return codigo_necessario_json(c);
  end if;
  select count(*) filter (where tipo in ('corte','indicacao'))
       - 10 * count(*) filter (where tipo = 'resgate')
    into total from carimbos where cliente_id = c.id;
  a := assinatura_atual(c.id);
  if a.id is null then
    return json_build_object('ok', true, 'nome', c.nome, 'carimbos', total,
      'codigo_indicacao', c.codigo_indicacao, 'foto', c.foto,
      'email', c.email, 'email_mascarado', mascarar_email(c.email),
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
      'pagamento_status', a.pagamento_status));
end $$;

create or replace function salvar_email(p_cliente uuid, p_nome text, p_whats text,
                                        p_dispositivo uuid, p_email text)
returns json language plpgsql security definer set search_path = public as $$
declare c clientes; em text := nullif(lower(trim(coalesce(p_email, ''))), '');
begin
  select * into c from clientes where id = p_cliente;
  if c.id is null or c.nome_norm <> trim(normalizar_nome(p_nome))
     or c.whatsapp <> normalizar_whats(p_whats) then
    return json_build_object('ok', false, 'erro', 'dados_incorretos');
  end if;
  if not dispositivo_confiavel(c.id, p_dispositivo) then
    return codigo_necessario_json(c);
  end if;
  if not email_valido(em) then
    return json_build_object('ok', false, 'erro', 'email_invalido');
  end if;
  update clientes set email = em where id = c.id;
  return json_build_object('ok', true, 'email', em,
                           'email_mascarado', mascarar_email(em));
end $$;

create or replace function liberar_dispositivo_email(p_nome text, p_whats text)
returns json language plpgsql security definer set search_path = public as $$
declare c clientes; t uuid;
        em text := lower(trim(coalesce(auth.jwt() ->> 'email', '')));
begin
  select * into c from clientes where whatsapp = normalizar_whats(p_whats);
  if c.id is null or c.nome_norm <> trim(normalizar_nome(p_nome)) then
    return json_build_object('ok', false, 'erro', 'dados_incorretos');
  end if;
  if em = '' or c.email is null or em <> c.email then
    return json_build_object('ok', false, 'erro', 'email_nao_confere');
  end if;
  insert into dispositivos_cliente (cliente_id) values (c.id) returning token into t;
  return json_build_object('ok', true, 'cliente_id', c.id, 'nome', c.nome,
                           'codigo_indicacao', c.codigo_indicacao, 'foto', c.foto,
                           'email', c.email,
                           'email_mascarado', mascarar_email(c.email),
                           'dispositivo_token', t);
end $$;

revoke all on function liberar_dispositivo_email(text, text) from public, anon;

grant execute on function liberar_dispositivo_email(text, text) to authenticated;

create or replace function confirmar_codigo(p_nome text, p_whats text, p_codigo text)
returns json language plpgsql security definer set search_path = public as $$
declare c clientes; ca codigos_acesso; t uuid;
begin
  select * into c from clientes where whatsapp = normalizar_whats(p_whats);
  if c.id is null or c.nome_norm <> trim(normalizar_nome(p_nome)) then
    return json_build_object('ok', false, 'erro', 'dados_incorretos');
  end if;
  select * into ca from codigos_acesso
   where cliente_id = c.id and not usado and expira_em > now()
   order by criado_em desc limit 1 for update;
  if ca.id is null then
    return json_build_object('ok', false, 'erro', 'codigo_expirado');
  end if;
  if ca.codigo_hash <> crypt(trim(coalesce(p_codigo, '')), ca.codigo_hash) then
    update codigos_acesso
       set tentativas = tentativas + 1, usado = (tentativas + 1 >= 5)
     where id = ca.id;
    return json_build_object('ok', false, 'erro', 'codigo_incorreto');
  end if;
  update codigos_acesso set usado = true where id = ca.id;
  insert into dispositivos_cliente (cliente_id) values (c.id) returning token into t;
  return json_build_object('ok', true, 'cliente_id', c.id, 'nome', c.nome,
                           'codigo_indicacao', c.codigo_indicacao, 'foto', c.foto,
                           'email', c.email,
                           'email_mascarado', mascarar_email(c.email),
                           'dispositivo_token', t);
end $$;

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
  insert into assinaturas (cliente_id, plano_id, barbeiro_id)
  values (c.id, p_plano, p_barbeiro) returning * into a;
  -- Link de pagamento é o do plano escolhido (cada plano tem o seu valor).
  select pagamento_link into link from planos where id = p_plano;
  return json_build_object('ok', true, 'assinatura_id', a.id,
                           'pagamento_link', coalesce(link, ''),
                           'infinitepay_link', coalesce(link, ''));
end $$;

grant execute on function
  cadastrar_cliente(text, text, text, uuid, text),
  meu_cartao(uuid, text, text, uuid),
  salvar_email(uuid, text, text, uuid, text),
  confirmar_codigo(text, text, text),
  assinar(uuid, text, text, uuid, uuid, uuid)
to anon, authenticated;
