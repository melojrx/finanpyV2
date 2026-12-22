# Plano de implementação da segurança do Finanpy

> **Execução:** usar Superpowers `executing-plans` em sequência, no checkout
> padrão, com TDD e revisão independente ao final. Desenho aprovado para
> execução local.

**Spec:** [Segurança de autenticação e operação](../specs/2026-12-22-finanpy-auth-hardening.md)

## 1. Limites e fechamento do cadastro

- [x] Verificar branch, status e ponta remota. Criar branch de trabalho a
  partir de `origin/main` no checkout padrão, com autorização.
- [x] Começar em `users/test_auth_security.py` com testes de GET/POST de cadastro fechado,
  ausência de usuário criado e de links públicos, reabertura explícita e
  respostas 429 com `Retry-After`. Cobrir os cinco endpoints, janela vencida,
  concorrência em PostgreSQL e isolamento por rota e origem.
- [x] Em `users/` e `core/`, aplicar a flag no servidor e nos quatro
  templates que anunciam cadastro, com configuração em `deploy/swarm/`.
  Aplicar o contador compartilhado aos POSTs e a limpeza de chaves antigas.
  Documentar atualização da cadeia de proxy e testar origem efetiva.
  Incluir teste de regressão para login, CSRF e contrato de token.
- [x] Rodar `python manage.py test users`, testes PostgreSQL e prévia pública
  local. Verificar login, ausência de cadastro, URL direta e mobile no
  navegador. Salvar e abrir capturas.

- [x] Revalidar após a revisão: recusar POST sem origem comprovada no
  Swarm, agrupar IPv6 por /64 e bloquear promoção sem peers configurados.
- [ ] Com autorização no ambiente de homologação, confirmar que somente
  o Tunnel fornece a origem aceita e validar dois clientes reais.

## 2. Django e admin

- [x] Atualizar o pin em `requirements.txt` após conferência oficial.
  Instalar em ambiente local e executar `pip check`. Adicionar
  `pip-audit` à validação existente em `.github/workflows/deploy.yml`.
  Validar saída em ambiente limpo. CVE-2026-137940 permanece no Pillow 13.0.0.
  O índice consultado ainda não oferece 13.1.0. O CI sinaliza a falha.
- [ ] Revisar e aprovar o roteiro preparado de Cloudflare Access para `/admin` e
  subcaminhos nos dois hosts. Após gate da borda, verificar sem sessão e
  pela identidade autorizada. Validar login comum e endpoints de saúde.
  Registrar dependências de token e plano de rotação do Hermes.

## 3. HTTPS e CSP

- [ ] Após aprovação da alteração de borda, publicar redirecionamento
  restrito aos hosts do Finanpy. Ler status e Location de `/`, `/login/`
  e `/signup/` via HTTP e validar HTTPS, path e query sem seguir loops.
- [ ] Em `templates/registration/`, `static/js/` e `core/`, começar por
  testes de cabeçalho e recursos usados. Aplicar observação, externalizar
  handlers, fazer fluxo real em navegador e registrar violações. Ativar
  bloqueio por superfície somente após o aceite de compatibilidade.

## 4. Logs, e-mail, interface e mídia

- [x] Em `users/views.py`, remover dados brutos dos eventos. Em
  `users/tests.py`, exigir ausência dos dados nas mensagens de log, mesma
  resposta de recuperação para conta existente e inexistente e e-mail
  local com link utilizável. Fazer inventário SMTP em leitura.
- [x] Em `templates/registration/login.html` e `templates/index.html`,
  remover o controle inoperante e as alegações sem comprovação. Testar
  desktop e mobile, inclusive erro e recarregamento.
- [x] Em `core/media_views.py`, `profiles/` e testes, implementar
  autorização pelo proprietário de mídia. Usar arquivo de teste existente
  e provar 404 anônimo/entre contas, leitura pelo dono e cache privado.
  Revisar junto com o desenho de autenticação antes do PR.

## 5. Backups, promoção e entrega

- [x] Em `docs/deployment.md` e documentação operacional versionada,
  substituir a referência à contingência desativada e registrar o
  roteiro de backup, restauração e inspeção de promoção.
- [ ] Inventariar backups e último workflow em leitura. Com aprovação
  do destino e da operação, validar backup externo e fazer restauração
  isolada. Conferir banco, mídia, idade e alerta por cópia vencida.
- [x] Em `scripts/homelab/` e `tests/scripts/`, reproduzir em simulação
  a falha da promoção quando houver evidência suficiente e testar
  diagnósticos e código de saída. Preservar o contrato de rollback.
- [ ] Executar `manage.py check`, `check --deploy`, `makemigrations
  --check --dry-run`, suíte Django, pytest, scripts do Swarm, build
  Tailwind e jornada pública em navegador. Reportar contagens e
  pendências. Solicitar revisão de segurança com diff e evidência.
  Aguardar os gates de publicação e repetir smoke nos dois hosts.
