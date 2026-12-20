# Barbearia TW — versão final online (passo a passo)

Agora tudo funciona entre celulares: o chefe muda preço no painel e muda
para todo mundo, funcionário cadastrado aparece para todos, o barbeiro lê
o QR e o cartão do cliente atualiza sozinho, e o carimbo de indicação 👥
cai automático quando o amigo assina e paga.

São 3 telas: `index.html` (cliente), `barbeiro.html` (barbeiros) e
`admin.html` (painel do chefe). O banco gratuito é o Supabase.

## Passo 1 — Criar o banco no Supabase (grátis)
1. Entre em supabase.com e crie a conta (pode entrar com o GitHub).
2. Clique em **New project**, nome: `barbearia-tw`, crie uma senha do
   banco (guarde) e escolha a região mais perto (São Paulo).
3. Espere o projeto ficar pronto (1–2 minutos).
4. No menu da esquerda, abra **SQL Editor** → **New query**.
5. Abra o arquivo `supabase-schema.sql` desta pasta, copie **tudo**,
   cole lá e clique em **RUN**. Tem que aparecer "Success".
6. Ainda no SQL Editor, defina o PIN do chefe Thiago Willian rodando
   (troque pelos 4 dígitos que ele quiser):
   `select definir_pin_chefe('SEU_PIN');`
   O PIN fica guardado embaralhado no banco, nunca escrito no app.
   Cliente nenhum consegue criar PIN nem entrar no painel.

## Passo 2 — Ligar o app ao banco
1. No Supabase: **Settings → API**.
2. Copie a **Project URL** e a chave **anon public**.
3. Abra o arquivo `config.js` desta pasta e cole os dois valores.
   (A chave anon é pública, pode ficar no site. Nunca cole a
   `service_role`, essa é secreta.)

## Passo 3 — Subir no GitHub
1. Crie um repositório novo no GitHub, por exemplo `barbearia-tw`.
2. Suba **todos os arquivos desta pasta** (index, barbeiro, admin,
   config.js, manifest.json, logo.jpg). O `supabase-schema.sql` e este
   LEIA-ME podem ir junto, sem problema.

## Passo 4 — Publicar no Vercel
1. Entre em vercel.com com a conta do GitHub.
2. **Add New → Project**, escolha o repositório `barbearia-tw` e
   clique em **Deploy** (não precisa mudar nenhuma configuração).
3. Pronto: o Vercel te dá o link, tipo `barbearia-tw.vercel.app`.
   - Cliente: `barbearia-tw.vercel.app`
   - Barbeiros: `barbearia-tw.vercel.app/barbeiro.html`
   - Painel do chefe: `barbearia-tw.vercel.app/admin.html`

## Passo 5 — Testar no iPhone (antes de divulgar)
1. Abra o link do cliente, crie um cartão com nome + WhatsApp.
2. Em outro celular, abra `barbeiro.html`, entre como Thiago com o PIN
   e leia o QR do cartão → o carimbo ✂️ aparece no celular do cliente.
3. No painel do chefe, mude o preço do Essencial → confira no celular
   do cliente: tem que ter mudado.
4. Cadastre um barbeiro funcionário no painel → ele aparece na tela
   "Sou barbeiro" e na escolha da assinatura em qualquer celular.
5. Indique um amigo pelo WhatsApp, ele assina → confirme o pagamento
   no painel → o carimbo 👥 cai sozinho no seu cartão.
6. Troque os valores de exemplo (preços, promoção, horário, endereço)
   pelos reais no painel do chefe.

## Pagamento da assinatura (InfinitePay)
- Hoje o fluxo é: cliente assina no app → paga (link da InfinitePay que
  o chefe cola no painel, ou combinado pelo WhatsApp) → o chefe toca em
  **Confirmar pagamento** no painel → plano fica verde e a indicação 👥
  é creditada na hora, uma vez só por amigo.
- Etapa seguinte (quando quiser automatizar de vez): ligar o webhook da
  InfinitePay para chamar a função `confirmar_pagamento` do banco com a
  chave secreta — aí nem o toque no painel é preciso. Confirmar antes
  as taxas e o recurso de assinatura/recorrência da InfinitePay.
- Cartão do cliente nunca é guardado no app: só na tela segura da
  InfinitePay.

## Regras que já estão valendo
- Planos sempre disponíveis para nova compra (botão Assinar liberado).
- Assinatura amarrada a nome + WhatsApp + barbeiro escolhido:
  verde "pode cortar" / vermelho "não pode cortar"; outro barbeiro não
  carimba assinatura alheia.
- Nome ou número errado: só aparece "Dados incorretos", sem mostrar
  assinatura de ninguém. Sem assinatura: "Você não possui assinatura".
- Chefe é o único que edita preços/promoção e cadastra funcionários
  (até 10, cada um com PIN próprio). Sessão do barbeiro dura 12 horas.
- Indicação 👥 só após assinar e pagar; serviço avulso continua com
  bônus manual confirmado pelo barbeiro.
