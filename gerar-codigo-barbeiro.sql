-- Barbearia TW — barbeiro gera o código de acesso na hora
-- Cole no SQL Editor do Supabase e RUN (ou execute via pg_net do raw).
-- Problema: código pedido pelo cliente vale só 10 minutos; vencido, a busca
-- do barbeiro não mostrava código nenhum e não tinha como gerar outro.
-- Agora a busca (Modo Barbeiro) e o painel do chefe têm o botão
-- "🔒 Gerar código de acesso": barbeiro logado gera um código novo de
-- 6 dígitos (invalida os antigos, vale 10 minutos) e manda no WhatsApp.
-- chefe_listar passa a trazer cliente_id p/ o botão do painel funcionar.

alter extension pgcrypto set schema public;

create or replace function barbeiro_gerar_codigo(p_token uuid, p_cliente uuid)
returns json language plpgsql security definer set search_path = public as $$
declare b barbeiros; c clientes; cod text; bytes bytea;
begin
  b := sessao_barbeiro(p_token);
  if b.id is null then
    return json_build_object('ok', false, 'erro', 'sessão expirada — entre de novo');
  end if;
  select * into c from clientes where id = p_cliente;
  if c.id is null then
    return json_build_object('ok', false, 'erro', 'dados_incorretos');
  end if;
  update codigos_acesso set usado = true
   where cliente_id = c.id and not usado;
  bytes := gen_random_bytes(3);
  cod := lpad(((get_byte(bytes,0) * 65536 + get_byte(bytes,1) * 256 + get_byte(bytes,2))
               % 1000000)::text, 6, '0');
  insert into codigos_acesso (cliente_id, codigo, codigo_hash)
  values (c.id, cod, crypt(cod, gen_salt('bf')));
  return json_build_object('ok', true, 'codigo', cod, 'cliente', c.nome);
end $$;

grant execute on function barbeiro_gerar_codigo(uuid, uuid) to anon, authenticated;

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

grant execute on function chefe_listar(uuid) to anon, authenticated;
