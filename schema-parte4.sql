create or replace function chefe_salvar_plano(p_token uuid, p_plano uuid, p_preco numeric, p_nome text)
returns json language plpgsql security definer set search_path = public as $$
declare b barbeiros;
begin
  b := sessao_barbeiro(p_token);
  if b.id is null or not b.chefe then return json_build_object('ok', false, 'erro', 'só o chefe'); end if;
  update planos set preco = p_preco, nome = coalesce(nullif(trim(p_nome), ''), nome)
   where id = p_plano;
  return json_build_object('ok', true);
end $$;
create or replace function chefe_cadastrar_barbeiro(p_token uuid, p_nome text, p_pin text)
returns json language plpgsql security definer set search_path = public as $$
declare b barbeiros; n int;
begin
  b := sessao_barbeiro(p_token);
  if b.id is null or not b.chefe then return json_build_object('ok', false, 'erro', 'só o chefe'); end if;
  if p_pin !~ '^\d{4}$' then return json_build_object('ok', false, 'erro', 'PIN precisa ter 4 dígitos'); end if;
  select count(*) into n from barbeiros where ativo and not chefe;
  if n >= 10 then return json_build_object('ok', false, 'erro', 'limite de 10 barbeiros funcionários'); end if;
  if exists (select 1 from barbeiros where ativo and pin_hash = crypt(p_pin, pin_hash)) then
    return json_build_object('ok', false, 'erro', 'esse PIN já está em uso');
  end if;
  insert into barbeiros (nome, pin_hash) values (trim(p_nome), crypt(p_pin, gen_salt('bf')));
  return json_build_object('ok', true);
end $$;
create or replace function chefe_desativar_barbeiro(p_token uuid, p_barbeiro uuid)
returns json language plpgsql security definer set search_path = public as $$
declare b barbeiros;
begin
  b := sessao_barbeiro(p_token);
  if b.id is null or not b.chefe then return json_build_object('ok', false, 'erro', 'só o chefe'); end if;
  update barbeiros set ativo = false where id = p_barbeiro and not chefe;
  delete from sessoes_barbeiro where barbeiro_id = p_barbeiro;
  return json_build_object('ok', true);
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
grant execute on function buscar_clientes(uuid, text) to anon, authenticated;
alter table config enable row level security;
alter table planos enable row level security;
alter table barbeiros enable row level security;
alter table sessoes_barbeiro enable row level security;
alter table clientes enable row level security;
alter table carimbos enable row level security;
alter table assinaturas enable row level security;
alter table indicacoes enable row level security;
drop policy if exists "config publica" on config;
