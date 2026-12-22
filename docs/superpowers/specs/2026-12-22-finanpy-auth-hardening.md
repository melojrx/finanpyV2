# Segurança de autenticação e operação do Finanpy

**Estado:** aprovada para execução local. **Data:** 22/12/2026.

## Evidências

No checkout, `/signup/` ainda aponta para uma view que cria contas ativas,
os quatro templates públicos oferecem cadastro, `/api/token/` usa a view
padrão do DRF e a configuração de limite em Django ainda é declarativa.
O Traefik define `X-Forwarded-Proto=https` para ambos os hosts. O lock de
produção fixa Django 5.2.5. O requisito mais recente da série LTS consultado
é 5.2.20. [Comunicado oficial](https://www.djangoproject.com/weblog/2026/dec/02/security-releases/)

A auditoria de 01/12 documenta HTTP 200 no login, backup de banco e mídia
datado de 14/09 e um workflow com promoção vermelha e digest em execução.
São evidências históricas. A sondagem atual recebeu 403 em ambos os hosts,
inclusive no readiness HTTPS. Ela não confirma o estado atual da borda,
do cadastro, dos backups ou do deploy.

## Desenho e aceite

1. **Limites e cadastro.** Fechar o cadastro público por padrão em todos
   os ambientes com `ALLOW_SIGNUP=false`. GET e POST devolvem 404, nenhuma
   conta é criada e landing, login, menu e rodapé deixam de anunciar
   cadastro. O provisionamento segue pelo admin autorizado ou pelo comando
   administrativo. A opção explícita de reabertura mantém CSRF e recebe
   limite. Login, admin, token e recuperação limitam POST. Proposta inicial
   por origem e rota em janela de 15 minutos: 20 para login e token, 10 para
   admin, 5 para recuperação e cadastro. A partir do limite, responder
   429 com `Retry-After` e manter GET acessível.
   Usar contador atômico compartilhado no banco já operado, com retenção
   e limpeza de janelas vencidas. Não guardar identificadores de formulário
   no contador. Em acesso local direto, usar o endereço da conexão.
   No Swarm, exigir peers individuais do Traefik e recusar autenticação
   sem IP repassado válido antes de consultar o contador. Agrupar IPv6
   por /64. Como a rede edge é compartilhada, comprovar em homologação
   que a origem aceita no Traefik é exclusivamente a do Tunnel antes
   do deploy. Limitar também na borda quando o plano suportar.
2. **Dependências e admin.** Atualizar para o patch 5.2.x mais recente
   comprovado e rodar `pip-audit` no CI. Decisões sobre exceções exigem
   justificativa e prazo. Aplicar Cloudflare Access com MFA ao caminho
   do admin nos dois domínios, com política individual. Testar URL da
   raiz administrativa e caminhos internos sem sessão e pelo acesso
   autorizado. Conferir que a política não interfere com login comum,
   API, estáticos e health. Preservar o contrato do token DRF do Hermes
   durante esta entrega. Tratar validade e rotação em rollout próprio
   com inventário de consumidores, teste de transição e autorização.
3. **HTTPS e CSP.** Usar redirecionamento na borda limitado aos dois
   hosts do Finanpy se houver outros serviços na zona. Preservar caminho
   e query e validar com cliente sem HSTS em cache. HTTP nunca entrega
   formulário e HTTPS carrega sem loop. Inventariar scripts e estilos,
   externalizar JavaScript inline e handlers do login e aplicar CSP
   primeiro em modo de observação. Migrar para bloqueio por superfície
   após rodar login, recuperação, admin e PWA em navegador, nas larguras
   desktop e mobile. Autorizar recursos externos apenas se usados.
4. **Logs, recuperação e confiança.** Registrar ação e resultado em
   valores fixos, sem e-mail, senha, chave de sessão, User-Agent ou
   erros brutos. Usar ID interno somente para eventos autenticados
   que precisam de correlação. Testar resposta pública de recuperação
   equivalente para e-mail existente e inexistente e emissão única em
   caixa de teste. Conferir o caminho SMTP em produção em leitura.
   Envio real depende de autorização própria. Remover o checkbox
   inoperante e alegações sem evidência na landing. A mídia em disco
   exige verificação de proprietário pelo caminho armazenado no banco
   e resposta privada. Validar avatar existente, acesso anônimo e
   entre contas com fixtures. Conferir o inventário de outros uploads
   antes de alterar a entrega de mídia.
5. **Recuperação operacional e promoção.** Confirmar se já há backup
   externo recorrente. Se faltar, propor cópia cifrada de banco e mídia,
   alerta de atraso e ensaio de restauração isolado com inventário.
   Proposta de cópia diária, com meta de perda de até 24 horas. Confirmar
   destino, retenção e meta de recuperação antes de ativar. Inspecionar
   a promoção e reproduzir em ambiente descartável o caso de digest
   ativo com workflow em falha. Melhorar o diagnóstico de migration,
   convergência, digest e readiness sem afrouxar o critério de sucesso.
   Atualizar o guia para o homelab e marcar a antiga VPS como desativada.

## Liberação

A implementação segue TDD no checkout padrão em branch própria baseada na
`main` remota. Revisão independente de autenticação e mídia antes do PR.
Commit, PR, alteração no Cloudflare, envio real e deploy dependem dos gates
do projeto. Antes da liberação, obter evidência de cadastro fechado, limites,
HTTPS e acesso administrativo pelos dois hosts. A recuperação de dados só
conta como comprovada após restauração isolada de cópia atual.
