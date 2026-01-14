# LLM Benchmark

Outil de benchmarking pour modèles LLM on-premise via Ollama. Exécute une batterie de prompts sur les modèles configurés et exporte les métriques de performance en CSV.

## Prérequis

- Ubuntu / Linux avec Bash
- [Ollama](https://ollama.ai) installé et accessible sur `http://localhost:11434`
- `jq` et `curl` installés

```bash
sudo apt install jq curl
```

## Fichiers

| Fichier | Description |
|---------|-------------|
| `benchmark_ollama.sh` | Script principal de benchmark |
| `models.conf` | Liste des modèles à tester (un par ligne, `#` pour commentaires) |
| `prompts.json` | Définition des prompts de test au format JSON |
| `results/` | Répertoire de sortie des résultats CSV |

## Usage rapide

```bash
# Lister les modèles disponibles dans Ollama
./benchmark_ollama.sh --list-models

# Lancer le benchmark avec les paramètres par défaut
./benchmark_ollama.sh

# Lancer avec options personnalisées
./benchmark_ollama.sh --runs 5 --temperature 0.1 --timeout 180 --out ./results/bench.csv
```

## Options CLI

| Option | Défaut | Description |
|--------|--------|-------------|
| `--models-file <path>` | `./models.conf` | Fichier de configuration des modèles |
| `--prompts-file <path>` | `./prompts.json` | Fichier des prompts de test |
| `--out <path>` | `./results/ollama_benchmark.csv` | Fichier CSV de sortie |
| `--runs <n>` | `3` | Nombre de runs mesurés (+ 1 warmup) |
| `--temperature <float>` | `0.2` | Température de génération |
| `--max-tokens <n>` | `800` | Nombre max de tokens générés |
| `--base-url <url>` | `http://localhost:11434` | URL de l'API Ollama |
| `--timeout <seconds>` | `120` | Timeout HTTP en secondes |
| `--overwrite` | - | Écrase le CSV existant |
| `--fail-fast` | - | Arrête au premier échec |
| `--log-file <path>` | - | Fichier de log optionnel |
| `--list-models` | - | Liste les modèles Ollama disponibles |
| `--help` | - | Affiche l'aide |

## Format des fichiers de configuration

### models.conf

```
# Modèles à tester
llama3:8b
qwen3:30b
mistral:7b
```

### prompts.json

```json
[
  {"id": "P1", "name": "Compréhension FR", "prompt": "Explique le concept de..."},
  {"id": "P2", "name": "Génération code", "prompt": "Écris une fonction Python..."}
]
```

## Métriques exportées (CSV)

- `timestamp` : Horodatage de l'exécution
- `model` : Nom du modèle testé
- `prompt_id` : Identifiant du prompt
- `run_type` : `warmup` ou `measured`
- `run_index` : Index du run (0 pour warmup)
- `prompt_tokens`, `completion_tokens` : Nombre de tokens
- `prompt_tokens_per_s`, `completion_tokens_per_s` : Débit en tokens/s
- `load_duration_s`, `prompt_eval_duration_s`, `eval_duration_s`, `total_duration_s` : Durées en secondes
- `status` : `success` ou `error`
- `error_message` : Message d'erreur le cas échéant

## Fonctionnalités

- **Idempotent** : Relancer le script ajoute des résultats avec timestamps uniques
- **Warmup automatique** : 1 run de warmup avant chaque série de mesures
- **Progression claire** : Affichage de l'avancement et résumé final
- **Robuste** : Continue malgré les erreurs (sauf `--fail-fast`)
- **Configurable** : Tous les paramètres modifiables via CLI
