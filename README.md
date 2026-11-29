# Frameworks Salesforce

Trois frameworks Apex réutilisables, indépendants de tout client, livrés par un pipeline CI/CD **sfdx-hardis** sur GitHub Actions.

| Framework | Répertoire | Rôle |
|---|---|---|
| Trigger | `frameworks/trigger` | `TriggerHandler` : un trigger par objet, logique dans une classe handler, contournement par handler. |
| Instance de traitement | `frameworks/processing` | `IProcessingHandler` / `AProcessingHandler` : chaque traitement asynchrone est tracé dans un enregistrement `ProcessingInstance__c` (statut, tentatives, relance), configuré par `ProcessingDefinition__mdt`, exécuté par `Processing_Queue`. |
| Web service sortant | `frameworks/webservice` | `AWebservice` : appel HTTP en étapes (requête, envoi, contrôle du code HTTP, mapping, erreurs), via Named Credential ; `ADto`, `AMapper`, `HttpMock_Test`. |

Les frameworks *processing* et *webservice* journalisent avec [Nebula Logger](https://github.com/jongpie/NebulaLogger) (package unlocked, sans namespace), installé automatiquement par le pipeline.

## Pipeline

| Événement | Workflow | Commande |
|---|---|---|
| Pull Request vers `main` | `check-deploy.yml` | `sf hardis:project:deploy:smart --check` : déploiement simulé et tests Apex, résultat commenté sur la PR |
| Push sur `main` (ou lancement manuel) | `process-deploy.yml` | `sf hardis:project:deploy:smart` : déploiement réel |

Configuration : `config/.sfdx-hardis.yml`
- `manifest/package.xml` : tout le contenu de `frameworks/` ;
- `testLevel: RunRepositoryTests` : seules les classes de test du dépôt sont exécutées ;
- `installedPackages` : Nebula Logger, installé avant le déploiement (aussi pendant les vérifications de PR) ;
- `manifest/package-no-overwrite.xml` : liste par défaut de sfdx-hardis (métadonnées jamais écrasées).

## Mise en place

1. Récupérer l'URL d'authentification de l'org cible :
   ```bash
   sf org display --verbose --json --target-org <alias> | jq -r .result.sfdxAuthUrl
   ```
2. GitHub → *Settings* → *Secrets and variables* → *Actions* → secret **`SFDX_AUTH_URL_MAIN`** = cette URL.
3. Pousser sur `main` (ou *Actions* → *Process Deployment* → *Run workflow*).

L'URL d'authentification contient un jeton de rafraîchissement : elle convient à une org de démonstration. Pour une org de production, préférer l'authentification JWT d'une application connectée (`SFDX_CLIENT_ID_MAIN` / `SFDX_CLIENT_KEY_MAIN`, cf. [documentation sfdx-hardis](https://sfdx-hardis.cloudity.com/salesforce-ci-cd-setup-auth/)).

## Déploiement local

```bash
sf project deploy start --manifest manifest/package.xml --target-org <alias> --test-level RunLocalTests
```
Nebula Logger doit être installé au préalable : `sf package install --package 04tg7000000IzRdAAK --security-type AdminsOnly --wait 20 --target-org <alias>`.
