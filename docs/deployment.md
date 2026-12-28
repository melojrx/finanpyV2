# Deploy do FinanPy no Homelab

A produção atual roda em Docker Swarm no homelab. A antiga VPS foi
desativada. As instruções de Docker Compose na VPS neste documento são
históricas. O desenho vigente está em
[deploy automatizado](superpowers/specs/2026-09-14-finanpy-homelab-automated-deploy-design.md).

## Autenticação e borda

- `ALLOW_SIGNUP=false` fecha o cadastro público. Provisionar contas pelo
  admin autorizado ou pelo comando administrativo.
- O controlador descobre os endereços individuais das tasks IPv4 do
  `urbanlive-edge_traefik` e do `finanpy-edge_cloudflared` na rede `edge`.
  O Tunnel resolve o destino `traefik` diretamente para a task do Traefik.
  O VIP do Swarm mascara a origem com um endereço compartilhado e não
  serve para a lista de permissão. O Traefik só aceita conexões da task do
  Tunnel nas rotas do FinanPy. O Django só aceita os IPs de cliente do
  Cloudflare quando o peer é o Traefik detectado. Em IPv6, o limite agrupa
  clientes por `/64`.
- Depois de substituir qualquer uma dessas tasks, refaça a promoção para
  atualizar os endereços. O controlador verifica prontidão externa e pode
  reverter o web se a rota não voltar.
- Para `finanpy.com.br` e `www.finanpy.com.br`, o Traefik usa o esquema que
  o Cloudflare envia em `CF-Visitor` pelo Tunnel para redirecionar HTTP a
  HTTPS. Verifique Location, caminho e query com um cliente sem HSTS em cache.
- O admin Django responde 404 em produção por padrão. Só habilite
  `ENABLE_DJANGO_ADMIN=true` depois de verificar Cloudflare Access com MFA
  em `/admin` e seus subcaminhos nos dois hosts.
- O CSP de autenticação e admin começa em modo de observação. Conferir
  o console em desktop e mobile e corrigir recursos sinalizados antes
  de ativar bloqueio. Testar login, recuperação, admin e instalação PWA.
- Inspecionar a configuração do SMTP sem exibir valores. Validar entrega
  com caixa autorizada antes de dar a recuperação por comprovada.

## Evidência de backup e promoção

Conferir data, inventário, retenção e destino da última cópia de banco e
mídia. Em um ambiente isolado, restaurar as duas partes, comparar com o
inventário e registrar tempo e resultado. A cópia operacional só fica
comprovada depois de um ensaio atual. Diagnosticar promoção com o estado
da migration e do serviço web, digest da task, saúde e readiness. Evitar
reiniciar ou invocar o wrapper manualmente enquanto o runner estiver ativo.

## Ensaio privado no Homelab

O ensaio usa `scripts/homelab/restore-private-stack.sh` no manager Swarm. O
backup deve conter `database.dump`, `media.tar.gz` e `source.inventory` em
`/srv/finanpy/backups/$BACKUP_ID`. O controlador recusa mídia existente,
compara inventário e mídia antes de iniciar `web` e não cria nem altera DNS.

O token atual do Tunnel é temporário durante esse ensaio. Sua rotação só ocorre
depois de `finanpy.com.br` estar publicado e validado, em autorização separada.
`ALLOWED_HOSTS` deve incluir `127.0.0.1,localhost`, usados exclusivamente pelos
healthchecks locais do contêiner.

## Deploy automatizado no Homelab

Um push em `main` executa testes, publica um digest GHCR e promove-o pelo
runner `homelab-finanpy-deploy`. Acompanhe o run pelo GitHub Actions; não rode
o wrapper manualmente em paralelo. Em falha, registre run, commit, digest,
estado de `finanpy_migrate` e `finanpy_web`, então inspecione os logs do
serviço afetado. O controlador não reverte banco nem remove volumes.

Enquanto o PyPI não publicar uma versão corrigida para a CVE-2026-137940,
o build usa o código oficial corrigido do Pillow, fixado por commit e
SHA-256. A compilação exige bibliotecas de desenvolvimento JPEG, zlib e
WebP e um compilador C. A imagem de execução carrega somente as bibliotecas
de runtime para esses formatos.

`python scripts/audit-python-dependencies.py` exige o artefato corrigido
instalado e audita as dependências com o catálogo do PyPI. Para Pillow,
usa 13.0.0 como base e exclui exclusivamente o aviso corrigido pela
revisão fixada. Quando sair a release com o patch, fixe sua versão em
`requirements.txt`, restaure `pip-audit -r requirements.txt` no CI e
remova o script e a compilação temporária do Pillow.

O runner usa o serviço systemd `actions.runner.finanpy.service` e pode executar
somente `/usr/local/sbin/deploy-finanpy-release` com o checkout autorizado.
Esse wrapper materializa a release por digest em `/srv/finanpy/releases/` e
delega migration, rollout e readiness ao controlador versionado. Secrets são
consultados apenas por nome no Swarm e nunca aparecem no summary da execução.

O Homelab segue o padrão do UrbanLive para estáticos: o build da imagem executa
`collectstatic`, WhiteNoise entrega `/static/` diretamente pelo processo Django
e não há volume persistente de estáticos. A mídia permanece no volume
`finanpy_media`; a rota explícita `/media/` delega a leitura ao Django apenas
quando `SERVE_MEDIA_FILES=true`. Ela não usa `django.conf.urls.static.static()`,
pois esse helper não registra URLs com `DEBUG=false`.

Para diagnosticar uma promoção sem abrir portas públicas:

```bash
gh run list --repo melojrx/finanpyV2 --branch main --limit 5
ssh -o BatchMode=yes melojr@100.93.170.120 \
  'sudo systemctl is-active actions.runner.finanpy.service; sudo docker service ps --no-trunc finanpy_migrate; sudo docker service ps --no-trunc finanpy_web'
```

## Ambiente Atual

Situação auditada em 2026-07-19:

- VPS: `root@38.52.128.62`.
- Hostname: `srvjosemaria`.
- Diretório da aplicação: `/srv/apps/finanpy`.
- Branch em produção: `main`.
- URL pública temporária: `https://www.investiorion.com/`.
- Domínio futuro previsto: `https://finanpy.com.br/`.
- Compose ativo: `/srv/apps/finanpy/docker-compose.vps.yml`.
- Containers esperados:
  - `finanpy-web-1`: Django/Gunicorn, publicado somente em
    `127.0.0.1:8001`.
  - `finanpy-db-1`: PostgreSQL 16.
- Nginx ativo é o do host, não um container deste stack.
- Configuração Nginx do host:
  - `/etc/nginx/sites-available/finanpy`.
  - `/etc/nginx/sites-enabled/finanpy`.
  - TLS via Certbot em `/etc/letsencrypt/live/investiorion.com/`.
  - `/static/` servido por alias de `/srv/finanpy/staticfiles/`.
  - `/media/` servido por alias de `/srv/finanpy/media/`.
  - tráfego da aplicação proxied para `http://127.0.0.1:8001`.

Validações HTTP confirmadas:

- `https://www.investiorion.com/` retorna `200`.
- `https://www.investiorion.com/login/` retorna `200`.
- `https://www.investiorion.com/admin/` redireciona para login do admin.
- `https://www.investiorion.com/manifest.webmanifest` retorna `200`.
- `https://www.investiorion.com/sw.js` retorna `200`.

Ao migrar para `finanpy.com.br`, atualizar pelo menos:

- DNS para a VPS.
- Nginx `server_name` e certificados.
- `ALLOWED_HOSTS`.
- `CSRF_TRUSTED_ORIGINS`.
- `SESSION_COOKIE_DOMAIN` e `CSRF_COOKIE_DOMAIN` em
  `core.settings_production`, hoje fixados para `.investiorion.com`.

## Arquivos de Deploy

- `Dockerfile`: imagem Django baseada em `python:3.13-slim`, com usuário
  não-root.
- `docker-compose.prod.yml`: serviços `web`, `db` e `nginx`.
- `docker-compose.vps.yml`: stack usado na VPS atual, com `web` e `db`; o Nginx
  roda no host.
- `docker/entrypoint.sh`: aguarda PostgreSQL, roda migrações e coleta estáticos.
- `docker/nginx.conf`: alternativa containerizada para servir `/static/`,
  `/media/` e proxy para o Django. Não é o Nginx ativo da VPS atual.
- `.github/workflows/deploy.yml`: deploy automático por SSH quando há push em
  `main` com mudanças fora de docs.
- `/srv/apps/finanpy/deploy.sh` na VPS: script operacional chamado pelo workflow.
- `.env.production.example`: exemplo de variáveis necessárias.

## Pré-requisitos na VPS

Instale Docker e o plugin Compose no Ubuntu:

```bash
sudo apt update
sudo apt install -y ca-certificates curl gnupg
sudo install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg | \
  sudo gpg --dearmor -o /etc/apt/keyrings/docker.gpg
sudo chmod a+r /etc/apt/keyrings/docker.gpg
echo \
  "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu \
  $(. /etc/os-release && echo "$VERSION_CODENAME") stable" | \
  sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
sudo apt update
sudo apt install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
```

## Configuração

Crie o arquivo de ambiente:

```bash
cp .env.production.example .env.production
```

Edite os valores:

- `SECRET_KEY`: gere uma chave longa e única.
- `ALLOWED_HOSTS`: domínio e/ou IP da VPS.
- `CSRF_TRUSTED_ORIGINS`: origens HTTPS do domínio.
- `POSTGRES_PASSWORD`: senha forte do banco.
- `SECURE_SSL_REDIRECT`: mantenha `true` quando houver HTTPS.

Para gerar uma `SECRET_KEY`:

```bash
python -c "from django.core.management.utils import get_random_secret_key; print(get_random_secret_key())"
```

## Fluxo de Deploy Atual

O fluxo normal é:

1. Push para `main`.
2. GitHub Actions executa `.github/workflows/deploy.yml`.
3. O workflow acessa a VPS por SSH como `root`.
4. Executa `/srv/apps/finanpy/deploy.sh`.
5. O script faz `git fetch origin main` e `git reset --hard origin/main`.
6. Rebuilda o serviço `web` com `docker-compose.vps.yml`.
7. Recria `finanpy-web-1`.
8. A imagem já contém os estáticos coletados durante o build imutável. As
   migrations no Homelab são aplicadas pelo serviço one-shot; o fluxo legado da
   VPS será desativado após a validação pública final.
9. O script valida `http://127.0.0.1:8001/`.

O workflow ignora mudanças puramente documentais (`docs/**`, `**.md` e
`.gitignore`). Para redeploy manual sem mudança de código, use o
`workflow_dispatch` com `force=true`.

## Subir Produção Manualmente

```bash
cd /srv/apps/finanpy
docker compose -f docker-compose.vps.yml --env-file .env.production up -d --build
```

Ver logs:

```bash
docker compose -f docker-compose.vps.yml --env-file .env.production logs -f web
```

Criar superusuário:

```bash
docker compose -f docker-compose.vps.yml --env-file .env.production exec web python manage.py createsuperuser
```

## HTTPS

Na VPS atual, HTTPS termina no Nginx do host com certificado Let's Encrypt para
`investiorion.com`. O container Django recebe o cabeçalho
`X-Forwarded-Proto: https` e `SECURE_SSL_REDIRECT=true` permanece habilitado.

Para um teste temporário por IP sem TLS, use:

```env
SECURE_SSL_REDIRECT=false
SECURE_HSTS_SECONDS=0
```

Não deixe essa configuração como produção final.

## Operação Básica

Aplicar migrations manualmente, se necessário:

```bash
docker compose -f docker-compose.vps.yml --env-file .env.production exec web python manage.py migrate
```

Coletar static manualmente:

```bash
docker compose -f docker-compose.vps.yml --env-file .env.production exec web python manage.py collectstatic --noinput
```

Parar:

```bash
docker compose -f docker-compose.vps.yml --env-file .env.production down
```

Backup simples do PostgreSQL:

```bash
docker compose -f docker-compose.vps.yml --env-file .env.production exec db \
  sh -c 'pg_dump -U "$POSTGRES_USER" "$POSTGRES_DB"' > backup_finanpy.sql
```

## Checklist de Produção

- [ ] `.env.production` criado e fora do Git.
- [ ] `SECRET_KEY` forte configurada.
- [ ] `ALLOWED_HOSTS` contém domínio/IP correto.
- [ ] `CSRF_TRUSTED_ORIGINS` contém as URLs HTTPS.
- [ ] `POSTGRES_PASSWORD` forte configurada.
- [ ] HTTPS configurado antes de habilitar HSTS definitivo.
- [ ] `docker compose -f docker-compose.vps.yml ... up -d --build` executado.
- [ ] Superusuário criado.
- [ ] Static e media servidos pelo Nginx do host.
