# AGENTS.md

- **[OBRIGATÓRIO]**: regra que não pode ser descumprida sem autorização explícita do responsável.
- **[RECOMENDADO]**: boa prática esperada; desvios devem ser justificados na resposta.

## 1. Contexto e objetivo

Repositório de provisionamento, configuração e manutenção da stack de observabilidade dos sistemas da empresa, implantada com Docker Compose. Não contém código de aplicação: apenas Compose, configurações dos componentes, dashboards, regras de alerta e scripts de bootstrap.

Prioridades, nesta ordem: segurança, confiabilidade (sem perda de telemetria), simplicidade e escalabilidade.

## 2. Stack e responsabilidades

| Componente                             | Versão (imagem)                                                                                  | Responsabilidade                                                                                                                                                               |
| -------------------------------------- | ------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| OpenTelemetry Collector (`otel`)       | `observabilidade/otelcol:0.165.0`, build local de `otel/opentelemetry-collector-contrib:0.165.0` | Recebe OTLP das aplicações, aplica limites e tratamento de atributos, encaminha para os backends com fila persistente. Opcionalmente faz scrape das métricas da própria stack. |
| OpenTelemetry Collector (`otel-infra`) | mesma imagem                                                                                     | Métricas do host (`host_metrics`) e dos containers (`docker_stats`) de cada VM.                                                                                                |
| Mimir                                  | `grafana/mimir:3.2.6`                                                                            | Armazenamento e consulta de métricas (modo monolítico, `-target=all`).                                                                                                         |
| Loki                                   | `grafana/loki:3.7.10`                                                                            | Armazenamento e consulta de logs (monolítico).                                                                                                                                 |
| Tempo                                  | `grafana/tempo:3.1.1`                                                                            | Armazenamento e consulta de traces; gera span metrics e service graph no Mimir.                                                                                                |
| Grafana                                | `grafana/grafana:13.3.1`                                                                         | Visualização, dashboards e alertas, tudo provisionado por arquivo.                                                                                                             |
| SeaweedFS                              | `chrislusf/seaweedfs:4.54`                                                                       | Object storage S3 (buckets `mimir`, `loki`, `tempo`) e painel admin.                                                                                                           |

O Tempo faz parte da stack mesmo quando não citado em descrições resumidas do projeto.

## 3. Arquitetura e estrutura de diretórios

Cada diretório de primeiro nível é um projeto Compose independente, implantado em uma VM própria. A raiz compõe todos para uso local.

| Diretório    | VM de destino        | Conteúdo                                                                                                                                  |
| ------------ | -------------------- | ----------------------------------------------------------------------------------------------------------------------------------------- |
| `storage/`   | OSS                  | `compose.yaml` (`volume-owner`, `seaweedfs`, `buckets`, `seaweed-admin`), `filer.toml`, `bootstrap-buckets.sh`, `seaweed-s3.json.example` |
| `telemetry/` | telemetry            | `compose.yaml`, `mimir.yaml`, `loki.yaml`, `tempo.yaml`                                                                                   |
| `grafana/`   | monitor              | `compose.yaml`, `provisioning/` (datasources, dashboards, alerting), `dashboards/` (JSON por pasta)                                       |
| `collector/` | cada VM de aplicação | `compose.yaml`, `collector.yaml` (`otel`), `collector-infra.yaml` (`otel-infra`), `collector.Dockerfile`                                  |
| raiz         | ambiente local       | `docker-compose.yaml` (projeto `observabilidade`): `include` dos quatro diretórios e overrides de endereços para a rede Compose local     |

Cada diretório tem seu `.env.example`. A raiz tem um `.env.example` próprio para o ambiente local.

- **[OBRIGATÓRIO]** Manter a separação por diretório/VM. Um componente não pode passar a depender de arquivos de outro diretório.
- **[OBRIGATÓRIO]** Endereços entre VMs vêm de variáveis (`TELEMETRY_HOST`, `GRAFANA_HOST`, `STORAGE_HOST`). Overrides para o ambiente local ficam somente no `docker-compose.yaml` da raiz.
- **[OBRIGATÓRIO]** Ao alterar porta, host ou variável usada entre componentes, atualizar o `compose.yaml` do diretório, o override da raiz e os `.env.example` afetados.

## 4. Fluxos de comunicação

| Origem                        | Destino                                                        | Protocolo/porta                               | Observação                                                                                                    |
| ----------------------------- | -------------------------------------------------------------- | --------------------------------------------- | ------------------------------------------------------------------------------------------------------------- |
| Aplicações                    | `otel`                                                         | OTLP gRPC `4317` / HTTP `4318`                | Pela rede Docker externa `otel`; portas OTLP não são publicadas no host.                                      |
| `otel`                        | Mimir                                                          | HTTP `9009` `/otlp/v1/metrics`                |                                                                                                               |
| `otel`                        | Loki                                                           | HTTP `3100` `/otlp/v1/logs`                   |                                                                                                               |
| `otel`                        | Tempo                                                          | HTTP `4320` (publicada) → `4318` `/v1/traces` | Local: `tempo:4318` direto.                                                                                   |
| `otel` (`MONITOR_STACK=true`) | Mimir, Tempo, Loki, Grafana, SeaweedFS (`9327`), self (`8888`) | scrape Prometheus                             | Exatamente **um** Collector em todo o ambiente deve ter `MONITOR_STACK=true`; mais de um duplica as métricas. |
| `otel-infra`                  | Mimir                                                          | HTTP `9009`                                   | `network_mode: host`; lê `/hostfs` e o socket Docker (somente leitura).                                       |
| Tempo (metrics generator)     | Mimir                                                          | `http://mimir:9009/api/v1/push`               | Exige Mimir e Tempo no mesmo projeto Compose (VM telemetry).                                                  |
| Mimir, Loki, Tempo            | SeaweedFS                                                      | S3 `8333`                                     | Identidade `telemetry`, restrita aos três buckets.                                                            |
| `buckets` (job)               | SeaweedFS                                                      | S3 `8333`                                     | Identidade `bootstrap`; cria os buckets se não existirem.                                                     |
| Grafana                       | Mimir `9009/prometheus`, Tempo `3200`, Loki `3100`             | HTTP                                          | Datasources com UIDs fixos `mimir`, `tempo`, `loki`.                                                          |

Correlação entre sinais (em `grafana/provisioning/datasources/datasources.yaml`): exemplars Mimir → Tempo, trace → logs (labels `service_name`, `deployment_environment_name`), trace → métricas (span metrics), log → trace (`trace_id` em structured metadata).

- **[OBRIGATÓRIO]** Não renomear os UIDs dos datasources nem dos dashboards: eles são referenciados por dashboards, alertas e correlações.
- **[OBRIGATÓRIO]** Preservar os nomes dos atributos usados na correlação (`service.name`, `deployment.environment.name`, `trace_id`) nos três lados: Collector, Loki (`otlp_config`) e datasources.

## 5. Padrões de configuração

### Compose

Todo serviço segue o mesmo bloco base, que deve ser mantido em serviços novos ou alterados **[OBRIGATÓRIO]**:

- imagem com versão explícita (nunca `latest`);
- `logging` `json-file` com `max-size: "10m"` e `max-file: "3"`;
- `cap_drop: [ALL]` (capabilities adicionadas só quando indispensáveis, como `CHOWN` no `volume-owner`) e `security_opt: [no-new-privileges:true]`;
- `restart`, `init: true` e `stop_grace_period: 45s` em serviços de longa duração;
- `healthcheck` quando a imagem permitir; dependências por `condition` (`service_healthy` / `service_completed_successfully`);
- arquivos de configuração montados como `:ro`;
- portas publicadas apenas em `${*_BIND_IP}` (IP privado ou `127.0.0.1`), nunca em `0.0.0.0` implícito.

### Componentes

- **[OBRIGATÓRIO]** Configurações dos backends usam `-config.expand-env=true` e `${VAR}` para credenciais e endpoints; não escrever valores sensíveis nos YAML.
- **[OBRIGATÓRIO]** Collector: `memory_limiter` é o primeiro processor de todo pipeline; exporters mantêm `sending_queue` e `retry_on_failure`. No `otel`, a fila é persistente (`file_storage` em `/state`, volume `collector-state`) e reaproveitada por âncoras YAML (`&sending_queue`, `&retry_on_failure`).
- **[OBRIGATÓRIO]** A versão da imagem base em `collector.Dockerfile` e a tag `observabilidade/otelcol` em `collector/compose.yaml` devem ser iguais.
- **[OBRIGATÓRIO]** Grafana é 100% provisionado: datasources com `editable: false` e `prune: true`; dashboards com `allowUiUpdates: false`. Alterações são feitas nos arquivos, nunca pela UI. Dashboards ficam em `grafana/dashboards/<pasta>/` (pasta = folder no Grafana).
- **[OBRIGATÓRIO]** Não usar parâmetros depreciados ou removidos na versão em uso. Consultar a documentação oficial **da versão fixada** antes de alterar qualquer configuração.
- **[RECOMENDADO]** Evitar duplicar valores; preferir variáveis, âncoras YAML e defaults dos componentes.

## 6. Boas práticas de observabilidade

- **[OBRIGATÓRIO]** Cardinalidade no Loki: só `service.name` e `deployment.environment.name` são labels de índice (`limits_config.otlp_config`). Outros atributos vão para structured metadata. Não adicionar labels de índice sem autorização.
- **[OBRIGATÓRIO]** Cardinalidade no Mimir: manter a remoção de `url.full`, `http.url`, `url.query`, `user.id` e `client.address` em `transform/metric_labels`. Não introduzir atributos com IDs, URLs completas ou dados de usuário em métricas.
- **[OBRIGATÓRIO]** Dados sensíveis: não remover os tratamentos existentes; novos atributos com dados pessoais devem ser descartados ou mascarados no Collector.
- **[OBRIGATÓRIO]** Manter a auto-observabilidade: scrape da stack (filtrado por `metric_relabel_configs` com `keep`), dashboard `saude-stack` e regras em `grafana/provisioning/alerting/rules.yaml`. Novo componente deve ser incluído no scrape, no dashboard e no alerta `stack-service-down`.
- **[RECOMENDADO]** Ao incluir métricas no scrape da stack, ampliar a regex de `keep` só com o necessário.
- **[RECOMENDADO]** Ajustar limites (`memory_limiter`, `mem_limit`, `queue_size`, limites de ingestão dos backends) em conjunto, explicando o impacto em memória e disco.

Estado atual de retenção (não alterar sem autorização): 90 dias nos três backends. Mimir `compactor_blocks_retention_period: 2160h`, Loki `retention_period: 2160h` (com `retention_enabled: true` e `delete_request_store: s3` no compactor), Tempo `block_retention: 2160h`. O SeaweedFS guarda uma única cópia dos dados (sem réplica).

## 7. Segurança

- **[OBRIGATÓRIO]** Nunca versionar `.env`, `storage/seaweed-s3.json` ou qualquer credencial (ver `.gitignore`). Não ler nem exibir o conteúdo de `.env` reais sem necessidade.
- **[OBRIGATÓRIO]** Arquivos `.example` contêm apenas placeholders ou valores vazios, nunca credenciais utilizáveis.
- **[OBRIGATÓRIO]** Não publicar portas novas nem trocar `*_BIND_IP` para interfaces públicas. Não expor as portas OTLP do Collector fora da rede `otel`.
- **[OBRIGATÓRIO]** Manter o menor privilégio: usuários não-root (`1000:1000` no SeaweedFS, `10001:10001` no Mimir e no Collector), montagens `:ro`, socket Docker somente leitura, identidades S3 limitadas por bucket (`telemetry`) e `Admin` só para o `bootstrap`.
- **[OBRIGATÓRIO]** Preservar as configurações de segurança do Grafana (`GF_AUTH_ANONYMOUS_ENABLED=false`, `GF_USERS_ALLOW_SIGN_UP=false`, `GF_SECURITY_ALLOW_EMBEDDING=false`, plugins sem preinstall/auto-update) e a desativação de telemetria externa (`usage_stats`, `analytics`, `reporting_enabled`, `-master.telemetry=false`).
- **[OBRIGATÓRIO]** `-s3.autoCreateBucket=false` deve ser mantido; buckets são criados só pelo `bootstrap-buckets.sh`.

## 8. Restrições para agentes de IA

**[OBRIGATÓRIO]** Sem autorização explícita do responsável **para a ação específica**, é proibido:

- executar deploys ou `docker compose up/down/restart` em qualquer VM que não seja o ambiente local de desenvolvimento;
- remover ou recriar volumes, buckets, diretórios de dados (`SEAWEED_DATA`, `SEAWEED_METADATA`) ou estado dos componentes (`docker compose down -v`, `docker volume rm`, `rm` em dados, `DELETE` S3);
- alterar retenção, `schema_config` do Loki ou parâmetros de armazenamento dos backends;
- atualizar versões de imagens;
- alterar regras de segurança, permissões, identidades S3, autenticação, portas publicadas ou `*_BIND_IP`;
- alterar a arquitetura (distribuição por VM, fluxos da seção 4, modo monolítico, novos componentes ou dependências);
- reescrever o histórico do git, fazer commit, push, merge ou criar tags;
- executar qualquer comando destrutivo ou irreversível.

Autorização dada para uma ação não se estende a outras. Na dúvida, perguntar antes.

## 9. Comandos de execução e validação

O repositório não possui scripts, Makefile ou CI de validação. Os comandos abaixo usam apenas as ferramentas e imagens já definidas no projeto.

Validação (não altera estado):

```sh
# Sintaxe e interpolação do Compose (com o .env correspondente presente)
docker compose config --quiet                      # raiz (ambiente local)
docker compose -f <diretorio>/compose.yaml config --quiet

# Collector: valida sem iniciar (exige a imagem construída e a rede externa "otel" no host)
docker compose run --rm --no-deps otel validate --config=/etc/otel/collector.yaml
docker compose run --rm --no-deps otel-infra validate --config=/etc/otel/collector-infra.yaml

# Loki: valida sem iniciar
docker compose run --rm --no-deps loki -config.file=/etc/loki.yaml -config.expand-env=true -verify-config

# JSON dos dashboards
for f in grafana/dashboards/*/*.json; do jq empty "$f" || echo "inválido: $f"; done
```

Mimir e Tempo não têm validação offline definida no projeto: valide subindo o ambiente local e consultando `/ready` (Mimir `:9009`, Tempo `:3200`, Loki `:3100`) e os logs do container.

Execução (somente ambiente local, a partir da raiz, com `.env` criado a partir de `.env.example`):

```sh
docker network create otel   # pré-requisito do serviço otel (rede externa)
docker compose up -d
docker compose ps            # todos healthy / buckets "exited (0)"
```

Health checks: Grafana `/api/health`, Collector `:13133/` (`otel`) e `:13134/` (`otel-infra`), SeaweedFS S3 responde `403` sem credencial.

## 10. Critérios obrigatórios para conclusão de tarefas

**[OBRIGATÓRIO]** Antes de concluir, o agente deve:

1. Executar as validações da seção 9 aplicáveis aos arquivos alterados.
2. Conferir impactos nos demais diretórios: variáveis, portas, UIDs, nomes de atributos e overrides da raiz.
3. Confirmar que nenhum pipeline do Collector perdeu `memory_limiter`, fila ou retry e que os três sinais continuam chegando aos backends.
4. Garantir que nenhuma credencial foi adicionada a arquivos versionados.
5. Atualizar `.env.example` e documentação afetados.
6. Informar na resposta: arquivos alterados, riscos e impactos, validações executadas e as que **não** puderam ser executadas (por exemplo, Docker indisponível) com o motivo.
