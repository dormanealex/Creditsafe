# Surveillance Creditsafe des débiteurs professionnels

Programme Harbour `creditsafe.prg` qui utilise l'API Creditsafe Connect v1 (Global Monitoring).

| Commande | Rôle |
|---|---|
| `creditsafe` | ouvre le **menu** (toutes les fonctions ci-dessous, plus le bilan, les réglages et le journal) |
| `creditsafe TEST` | teste les identifiants et liste les portefeuilles du compte |
| `creditsafe SURVEIL` | met en surveillance les débiteurs de `DebSiren.dbf` (par SIREN, ou par nom + adresse si le SIREN manque) |
| `creditsafe ALERTES` | récupère les alertes dans `CsAlertes.dbf` |
| `creditsafe RETIRER SC` | mode SC : retire de la surveillance les dossiers en état S, Y ou Z (voir [Retirer les surveillances inutiles](#retirer-les-surveillances-inutiles-mode-sc)) |

Arguments facultatifs : **séries** en 2ᵉ position, **fichier de paramètres** en 3ᵉ :

```
creditsafe SURVEIL ABC,DEF
creditsafe SURVEIL ABC,DEF d:\autre.ini
creditsafe SURVEIL TOUT                    (tout le fichier, même si le .ini indique des séries)
creditsafe SURVEIL d:\autre.ini            (ancienne forme, toujours acceptée)
```

Un 2ᵉ argument sans point ni chemin est lu comme une liste de séries. Si elle est invalide, le programme s'arrête
avec un message dans le journal.

**Tâches planifiées** : indiquez toujours la fonction (`creditsafe ALERTES`, `creditsafe SURVEIL`). Sans argument,
le programme ouvre le menu et attend qu'on appuie sur une touche.

## Menu

`creditsafe` sans argument (ou `creditsafe MENU [fichier.ini]`) affiche l'environnement (SANDBOX/LIVE), le mode
(simulation ou réel) et le nombre maximum de débiteurs, puis propose :

| Choix | Fonction |
|---|---|
| 1 | **Séries à traiter** (ex. `ABC,DEF` ; vide = tout le fichier), **pour la session seulement** |
| 2 | Mettre en surveillance les débiteurs (comme `creditsafe SURVEIL`). En mode réel, une confirmation rappelle les séries et le maximum |
| 3 | Récupérer les alertes (comme `creditsafe ALERTES`) |
| 4 | **Retirer les surveillances inutiles** (mode SC ; grisé en mode 11bis) : liste des sociétés à retirer, puis retrait après confirmation (voir plus bas) |
| 5 | **Débiteurs à vérifier** : liste (TBrowse) des `A_VERIFIER` au dernier traitement de chaque débiteur : CA, débiteur, CP, ville, société proposée, sa ville, SIREN, note (en jaune si faible ; lignes de simulation en cyan). Molette, flèches, PgUp/PgDn. Colonne **Confiance** : note et barre colorée (vert = forte, au moins `SCORE_AUTO` ; jaune = moyenne, de `SCORE_AUTO` − 15 à `SCORE_AUTO` − 1 ; rouge = faible). Clic sur une ligne : détail, débiteur et société proposée côte à côte, **jauge de confiance** (niveau en clair et repère du seuil de surveillance automatique), avec la 2ᵉ société trouvée. Boutons **< Précédent** / **Suivant >** (ou flèches, PgUp/PgDn), **Reporter le SIREN**, **Rejeter** (voir plus bas) et **Copier le SIREN**. Après un report ou un rejet depuis le détail, le débiteur suivant s'affiche |
| 6 | **Sociétés sous surveillance** : sociétés des portefeuilles `DEB-...` lues chez Creditsafe, complétées par le suivi (CA, débiteur, ville, date d'ajout). Si Creditsafe est injoignable, liste du suivi (ajouts en mode réel), avec un avertissement. Bouton **Copier le SIREN** |
| 7 | Bilan du fichier de suivi : nombre de débiteurs par statut (dernier traitement de chacun), en réel et en simulation |
| J | Consulter le journal dans le Bloc-notes |
| C | **Configuration** : sous-menu ci-dessous |
| 0 | Quitter (ou Échap) |

Sous-menu **Configuration** (Échap ou 0 : retour au menu principal) :

| Choix | Fonction |
|---|---|
| 1 | Passer en mode réel ou en simulation, **pour la session seulement** (confirmation pour passer en réel) |
| 2 | Nombre maximum de débiteurs à traiter, **pour la session seulement** |
| 3 | Tester la connexion Creditsafe (comme `creditsafe TEST`) |
| 4 | Modifier les paramètres dans le Bloc-notes, puis les recharger |
| M | Changer de mode (11bis ↔ SC), puis retour au menu principal du nouveau mode |

Le menu s'ouvre dans une **fenêtre Windows** (GTWVT, fourni avec Harbour) et se pilote **à la souris** :

* un clic sur un choix le lance (le survol le met en surbrillance) ;
* les questions et les fins de traitement affichent des **boutons cliquables** (Oui / Non, Retour au menu…) ;
* pendant un traitement, le bouton **Arrêter** (ou Échap) arrête proprement après le débiteur en cours ;
* la croix de la fenêtre fait de même, puis ferme le programme ;
* la fenêtre fait 43 lignes de 132 colonnes (police de 18 pixels, réduite automatiquement sur un petit écran) ;
  agrandir la fenêtre agrandit les caractères.

Lancé par double-clic, le programme ferme la console vide ouverte par Windows. Les lancements avec argument
(`SURVEIL`, `ALERTES`, `TEST`, donc les tâches planifiées) restent en console, sans fenêtre.

Au clavier, on choisit avec les flèches et Entrée, ou en tapant le chiffre (ou la lettre). Les séries (choix 1) et
les choix 1 et 2 de Configuration ne modifient pas le fichier `.ini` : ils sont signalés « modifié pour cette session »
et sont perdus à la sortie, ou quand on recharge les paramètres (Configuration, choix 4).

## Compilation (Windows)

```
hbmk2 creditsafe.hbp
```

Le programme utilise `MSXML2.ServerXMLHTTP.6.0` via `hbwin` : rien d'autre à installer.

**Installation** : copier `creditsafe.exe` dans `C:\Deparcom`, et les deux `.ini` (avec vos identifiants) dans
`C:\Deparcom\Creditsafe`. Sans `.ini`, le programme en crée un par défaut à cet endroit et s'arrête.

## Emplacement des fichiers

`creditsafe.exe` est installé dans `C:\Deparcom`, avec les fichiers du mode SC. Les fichiers du mode 11bis sont
dans `C:\Dbase`. Les fichiers du programme (des deux modes) sont rangés à part, dans le sous-dossier
`C:\Deparcom\Creditsafe`, créé automatiquement :

```
C:\Dbase\
   DebSiren.dbf                                  données du mode 11bis, seulement lues
C:\Deparcom\
   creditsafe.exe
   Scdeb1.dbf, SCDEB2.DBF                        données du mode SC, seulement lues
   Creditsafe\
      creditsafe.ini, SCcreditsafe.ini           paramètres
      CsSuivi.dbf, SCSuivi.dbf (+ .cdx)          suivi des mises en surveillance
      CsAlertes.dbf, SCAlertes.dbf (+ .cdx)      alertes
      creditsafe.log, SCcreditsafe.log           journaux
      creditsafe.etat, SCcreditsafe.etat         dernières séries, reprise du retrait
      creditsafe.stop, SCcreditsafe.stop         fichiers d'arrêt (créés à la demande)
```

* Les fichiers de données sont cherchés dans `[GENERAL] DOSSIER_DONNEES` (`C:\Dbase` dans `creditsafe.ini`, mode
  11bis), sinon dans le **dossier du programme** (`C:\Deparcom`, mode SC), quel que soit le dossier courant : une
  tâche planifiée fonctionne même si son champ « Commencer dans » est vide.
* Les fichiers du programme sont dans le **dossier du `.ini`** (`C:\Deparcom\Creditsafe`).
* Un nom avec un chemin complet est utilisé tel quel. Pour changer les emplacements sans recompiler :
  `[GENERAL] DOSSIER_DONNEES` et `DOSSIER_TRAVAIL` (un chemin relatif part du dossier du programme).
* L'ancien paramètre `DOSSIER` n'est plus utilisé : un avertissement l'indique dans le journal.

**Passage à cette version** : au premier lancement, les fichiers restés à l'ancienne place (à côté du programme,
dans le dossier des données, dans l'ancien `DOSSIER` ou dans le dossier courant) sont **déplacés automatiquement** dans `Creditsafe\` : `.ini`,
suivi, alertes (avec leurs index et les anciennes versions `_av`), journal et `.etat`. Chaque déplacement est
écrit dans le journal, donc l'historique et la position de reprise sont conservés. Si un fichier est ouvert par
un autre programme, le traitement s'arrête avec un message : fermez-le et relancez. Si un fichier existe déjà
aux deux places, celui de `Creditsafe\` est gardé et l'autre est signalé.

## Paramétrage : `creditsafe.ini`

Tout est modifiable sans recompiler : les dossiers (voir plus haut), le fichier débiteurs (`DebSiren.dbf`),
les noms des champs (SIREN, CA, CODERELA, NOM, ADRESSE, CP, VILLE), un filtre facultatif, l'environnement (SANDBOX/LIVE), le préfixe
des portefeuilles, etc. Les identifiants peuvent être mis dans les variables d'environnement
`CREDITSAFE_USER` / `CREDITSAFE_PASSWORD` plutôt que dans le fichier.

`SIMULATION=1` est le réglage par défaut : le programme cherche les sociétés mais ne crée rien chez Creditsafe.

## Fichiers DBF et index

* Tous les DBF sont ouverts avec le RDD **SIXCDX** (index `.cdx` compatibles SIx Driver / Comix).
* **Codepage des DBF : FR850** (`[GENERAL] CODEPAGE_DBF=FR850`). Harbour convertit automatiquement les données
  vers le codepage du programme (`CODEPAGE=FRWIN`).
* `DebSiren.dbf` est ouvert en partagé, en lecture seule. Son `.cdx` de production est ouvert s'il existe,
  mais la lecture se fait dans l'ordre physique.
* `CsSuivi.dbf` et `CsAlertes.dbf` sont créés avec un index de production `.cdx`. Les tags manquants sont
  recréés automatiquement, ce qui demande que le fichier ne soit pas ouvert par un autre programme à ce moment-là :

| Fichier | Tag | Clé |
|---|---|---|
| CsSuivi.cdx | CLE | `SERIE+SIREN_ORI` |
| | SIREN | `SIREN` |
| | CSID | `CS_ID` |
| | PORTF | `PORTF_NOM+SIREN` |
| CsAlertes.cdx | NOTIF | `NOTIF_ID` |
| | SIREN | `SIREN+DTOS(D_EVT)` |
| | DATE | `DTOS(D_EVT)` |
| | CSID | `CS_ID` |

## Deux modes d'utilisation : 11bis et SC

Le programme gère deux fichiers de débiteurs, chacun avec son propre fichier de paramètres, et donc ses propres
fichiers de suivi, d'alertes, de journal, de dernières séries (`.etat`) et d'arrêt :

| | Mode **11bis** (par défaut) | Mode **SC** |
|---|---|---|
| Paramètres | `creditsafe.ini` | `SCcreditsafe.ini` |
| Débiteurs | `DebSiren.dbf` | `Scdeb1.dbf` |
| Identifiant du débiteur | `CA` | `NUMERODOSS` (affiché « Dossier ») |
| Séries | 3 premiers caractères de `CA`, tag `CA` | 4 premiers caractères de `CODERELA`, tag `CODERELA` |
| Filtre | `AllTrim(TYPDEB)=="PROF"` | `SD>0` (montant dû) |
| Portefeuilles | `DEB-` + 2 premières lettres du CA | `SC-DEB-` + **mois du champ `DATE`** (ex. `SC-DEB-2026-11`, `0000-00` sans date) |
| Suivi / alertes | `CsSuivi.dbf` / `CsAlertes.dbf` | `SCSuivi.dbf` / `SCAlertes.dbf` |
| Journal | `creditsafe.log` | `SCcreditsafe.log` |
| Retrait des surveillances inutiles | — | dossiers en état `S`, `Y` ou `Z` dans `SCDEB2.DBF` |

**Choisir le mode** : mot-clé `SC` (ou `11BIS`) sur la ligne de commande, à n'importe quelle place après la fonction.

```
creditsafe SC                          (menu en mode SC)
creditsafe SURVEIL ABCD,EFGH SC        (tâche planifiée en mode SC)
creditsafe ALERTES SC
creditsafe RETIRER SC                  (retrait des surveillances inutiles)
creditsafe SURVEIL PJB                 (mode 11bis, comme avant)
```

Dans le menu, l'en-tête affiche le mode, et le choix **Configuration > M. Changer de mode** bascule de l'un à l'autre (paramètres,
journal et dernières séries rechargés). Le fichier `SCcreditsafe.ini` du dépôt n'a pas d'identifiants : renseignez
`UTILISATEUR` et `MOT_DE_PASSE` (ou utilisez les variables `CREDITSAFE_USER` / `CREDITSAFE_PASSWORD`, communes aux
deux modes).

Paramètres qui distinguent les modes (dans chaque `.ini`) :

* `[GENERAL] NOM_MODE` : nom affiché (11bis, SC) ;
* `[CHAMPS] CA` et `LIBELLE_CA` : champ et libellé de l'identifiant du débiteur ;
* `[SELECTION] CHAMP_SERIE`, `LONGUEUR_SERIE`, `TAG_SERIE` : champ, longueur et tag d'index des séries ;
* `[PORTEFEUILLE] CHAMP_GROUPE`, `LONGUEUR_GROUPE` : regroupement en portefeuilles. Un champ date donne un portefeuille
  par mois (`AAAA-MM`) ; vide = 2 premières lettres du CA, sinon de CODERELA (mode 11bis).

Si la colonne `SERIE` d'un fichier de suivi existant est trop courte pour le regroupement choisi, elle est élargie
automatiquement (ancienne version gardée sous `<suivi>_av.dbf`).

## Sélection par séries

Une **série** est formée des **3 premiers caractères du CA** (en majuscules). Pour ne traiter que certaines séries :

```ini
[SELECTION]
SERIES=ABC,DEF
TAG_CA=CA
```

* `SERIES` vide (ou `TOUT` en argument) : tout le fichier des débiteurs.
* Les séries sont lues **par le tag d'index du CA** (`TAG_CA`, clé `CA`) : `dbSeek` sur chaque série, puis lecture
  tant que le CA commence par la série. Le journal indique `--- Serie ABC` au début de chaque série, ou
  « aucun débiteur dans le fichier ».
* Sans tag utilisable (absent, ou clé différente de `CA`, `UPPER(CA)` ou `CA+...`), tout le fichier est lu et seules
  les séries demandées sont gardées, avec un avertissement dans le journal.
* Le `FILTRE` (ex. `TYPDEB=="PROF"`) s'applique en plus.
* Les **portefeuilles** Creditsafe restent regroupés par les **2** premières lettres du CA.
* Le suivi, la liste des débiteurs à vérifier et le bilan portent toujours sur tout le suivi.
* Dans le menu, le choix **1. Séries à traiter** modifie les séries pour la session.
* **Dernières séries traitées** : à chaque mise en surveillance lancée depuis le menu, les séries sont enregistrées
  dans `creditsafe.etat` (dans `Creditsafe\`, à côté du `.ini`, non versionné). Le menu les reprend à l'ouverture suivante
  (« [derniere serie traitee le …] » dans l'en-tête). Les séries passées en argument restent prioritaires.
  Les lancements en ligne de commande (tâches planifiées) n'utilisent pas ce fichier et ne le modifient pas :
  sans argument, ils prennent les séries du `.ini`.

## Fonctionnement de `SURVEIL`

1. Authentification : `POST /authenticate`, puis jeton `Bearer`, renouvelé automatiquement en cas de 401.
2. Pour chaque débiteur de `DebSiren.dbf` qui a un SIREN ou un SIRET (ou, sans SIREN, un nom et un code postal
   ou une ville : voir plus bas) :
   * **série** = 2 premières lettres de `CA`, sinon de `CODERELA`, sinon `SERIE_PAR_DEFAUT` ;
   * **portefeuille** = `PREFIXE_NOM` + série (ex. `DEB-AB`), créé s'il n'existe pas
     (`POST /monitoring/portfolios`), avec facultativement les e-mails d'alerte et la copie des règles
     d'un portefeuille modèle ;
   * contrôle du SIREN (le SIRET est ramené à 9 chiffres, puis clé de Luhn) ;
   * recherche : `GET /companies?countries=FR&regNo=<SIREN>`. Le siège est choisi en priorité, sinon une société active ;
   * ajout : `POST /monitoring/portfolios/{id}/companies` avec `personalReference` = CA (ou CODERELA)
     et `freeText` = nom du débiteur.
3. Chaque traitement est tracé dans **`CsSuivi.dbf`** :

| Champ | Contenu |
|---|---|
| DATE_TRT, HEURE, MODE | date, heure, REEL ou SIMUL |
| SERIE, CA, CODERELA, NOM_DEB, DEB_RECNO | débiteur d'origine |
| ADR_DEB, CP_DEB, VILLE_DEB | adresse du débiteur (utilisée pour la recherche par nom) |
| METHODE, SCORE | `SIREN` ou `NOM` ; note de la recherche par nom (sur 100) |
| SIREN_ORI / SIREN | valeur du fichier (`N:…` = clé nom + adresse) / SIREN normalisé ou trouvé |
| CS_ID, SAFENO, CS_REGNO | identifiant Creditsafe (connectId), safe number, n° d'immatriculation |
| CS_NOM, CS_ADRESSE, CS_CP, CS_VILLE, CS_STATUT, CS_TYPE, NB_RESULT | société trouvée |
| PORTF_NOM, PORTF_ID | portefeuille |
| STATUT | `AJOUTE`, `DEJA`, `INTROUVABLE`, `INVALIDE`, `ERREUR`, `SIMULE`, `A_VERIFIER` |
| HTTP, MESSAGE | code retour et message de l'API |

Le programme peut être relancé sans risque. Les couples série + SIREN déjà `AJOUTE`, `DEJA` ou `INVALIDE` (en mode REEL)
sont ignorés. Les `INTROUVABLE` et `ERREUR` sont retentés.

Un `CsSuivi.dbf` créé par une version précédente reçoit automatiquement les nouveaux champs : l'ancien fichier est
gardé sous `CsSuivi_av.dbf` et ses enregistrements sont recopiés (le fichier doit être libre à ce moment-là).

## Retirer les surveillances inutiles (mode SC)

Un dossier dont le champ `ETAT` vaut **S**, **Y** ou **Z** dans `C:\Deparcom\SCDEB2.DBF` n'a plus besoin d'être
surveillé. La liaison avec `Scdeb1.dbf` se fait par `NUMERODOSS`.

```
creditsafe RETIRER SC          (fiches de SCDEB2 modifiées depuis le passage précédent)
creditsafe RETIRER TOUT SC     (relecture complète de SCDEB2)
```

Dans le menu : choix **4**. La liste montre les surveillances concernées (dossier, débiteur, société, portefeuille,
état, date de mise à jour) et l'action prévue. Boutons **Retirer (n)** (avec confirmation), **Tout relire** /
**Depuis la dernière fois**, **Actualiser**, **Retour au menu**.

Fonctionnement :

1. **Lecture incrémentale** : seules les fiches de `SCDEB2` dont `UPDATED_AT` (`AAAAMMJJ_HHMMSS`) est postérieur ou
   égal à la position enregistrée sont lues. La position est gardée dans `SCcreditsafe.etat`, section `[RETRAIT]`
   (`DERNIERE_MAJ`), dans `C:\Deparcom\Creditsafe`. Avec un tag d'index sur `UPDATED_AT` (`TAG_MAJ`, ou trouvé automatiquement), la lecture part
   directement de cette position ; sinon le fichier est parcouru.
2. Les surveillances viennent du **suivi** (`SCSuivi.dbf`) : dernière ligne `AJOUTE` / `DEJA` en mode réel de chaque
   dossier, avec l'identifiant du portefeuille et de la société chez Creditsafe.
3. **Société partagée** : si la même société, dans le même portefeuille, sert aussi à un dossier encore actif
   (état hors S/Y/Z et accepté par le filtre `SD>0`), elle est **gardée** (ligne en jaune, « Gardée (dossier) »).
   Les dossiers en double (même mois, même SIREN), regroupés sur une seule ligne du suivi, sont pris en compte :
   la société n'est retirée que quand tous ces dossiers sont en S, Y ou Z.
4. Retrait chez Creditsafe : `DELETE /monitoring/portfolios/{portefeuille}/companies/{société}` (une société déjà
   absente, réponse 404, est considérée comme retirée). Une ligne **`RETIRE`** est écrite dans le suivi et dans le journal.
5. La position n'avance que sur ce qui a été traité : après une erreur ou une interruption (Échap, fichier d'arrêt),
   le passage suivant reprend à la plus ancienne surveillance non retirée. En **simulation**, rien n'est supprimé et la
   position ne bouge pas.

La **mise en surveillance** (`SURVEIL`) écarte aussi ces dossiers (compteur « Ecartées : dossier en état S,Y,Z » du
bilan). Un dossier retiré qui repasse dans un autre état est de nouveau mis en surveillance au passage suivant.
Les sociétés ajoutées à la main sur le site Creditsafe (absentes du suivi) ne sont pas concernées.

Paramètres (`SCcreditsafe.ini`, section `[RETRAIT]`) :

| Clé | Valeur | Rôle |
|---|---|---|
| `FICHIER_ETATS` | `SCDEB2.DBF` (dossier du programme) | fichier des états (vide = fonction désactivée, cas du mode 11bis) |
| `CHAMP_CLE` | `NUMERODOSS` | champ de liaison avec l'identifiant du débiteur (`[CHAMPS] CA`) |
| `CHAMP_ETAT` | `ETAT` | champ de l'état |
| `VALEURS` | `S,Y,Z` | états qui rendent la surveillance inutile |
| `CHAMP_MAJ` | `UPDATED_AT` | date de mise à jour, pour la reprise |
| `TAG_MAJ` | vide | tag d'index sur `UPDATED_AT` (vide = recherche automatique) |
| `EXCLURE_SURVEIL` | `1` | 1 = `SURVEIL` écarte aussi ces dossiers |
| `CHAMP_DATE_SURVEIL` | `AUDIENCE` | reçoit la date du jour quand le dossier est mis en surveillance (vide = aucune mise à jour) |

**Date de mise en surveillance** : en mode réel, quand `SURVEIL` met une société en surveillance pour un dossier
(statut `AJOUTE`, ou `DEJA` si Creditsafe la surveillait déjà), le champ `AUDIENCE` de ce dossier dans `SCDEB2.DBF`
reçoit la date du jour. `SCDEB2` est ouvert en partage ; seule la fiche du dossier est verrouillée, le temps de
l'écriture, et `UPDATED_AT` n'est pas modifié. Le journal indique la date écrite et l'ancienne valeur
(`[AUDIENCE = 11/12/2026, avant 15/01/2026]`), et le bilan compte les mises à jour. Si la fiche est verrouillée
par un autre programme (5 essais), si le dossier est absent de `SCDEB2` ou si le fichier ne peut pas être ouvert en
écriture, la surveillance est quand même faite et le journal le signale. Rien n'est écrit en simulation.

* **Doublons** : un dossier du même mois avec le même SIREN qu'un dossier mis en surveillance (même société, une
  seule surveillance) reçoit lui aussi la date du jour (ligne `DOUBLE` dans le journal).
* **Rattrapage** : à chaque passage, un dossier déjà sous surveillance dont `AUDIENCE` est **vide** est complété :
  avec la date de la ligne `AJOUTE` / `DEJA` du suivi pour le dossier lui-même (ligne `SURVEILLE`, utile après une
  fiche verrouillée ou pour les surveillances faites avant cette version), avec la date du jour pour un doublon
  arrivé depuis. Un champ déjà renseigné n'est pas modifié par ce rattrapage.

## Interrompre un traitement en cours

`SURVEIL`, `ALERTES` et `RETIRER` peuvent être arrêtés proprement en cours de route :

* **touche Échap** dans la fenêtre du programme ;
* ou **création du fichier d'arrêt** `creditsafe.stop` dans le dossier des fichiers (`[GENERAL] FICHIER_ARRET`).
  C'est le moyen à utiliser quand le programme tourne en tâche planifiée, sans fenêtre. Par exemple :
  `type nul > C:\Deparcom\Creditsafe\creditsafe.stop`.

Le débiteur en cours (ou la page d'alertes en cours) est terminé. Le programme s'arrête ensuite normalement :
fichiers fermés, bilan écrit dans le log, fichier d'arrêt supprimé. Un fichier d'arrêt resté d'une fois précédente
est supprimé au démarrage. Pour reprendre, il suffit de relancer : en mode REEL, les débiteurs déjà traités
sont sautés. Éviter Ctrl+C, Alt+C ou la fermeture de la fenêtre, qui coupent le programme sans fermer les fichiers.

## Débiteurs sans SIREN : recherche par nom et adresse

Avec `[RECHERCHE] PAR_NOM=1`, un débiteur sans SIREN est recherché par son nom (`[CHAMPS] NOM`) et son adresse
(`[CHAMPS] ADRESSE`, `CP`, `VILLE`). Plusieurs champs peuvent être concaténés, par exemple `ADRESSE=ADR1+ADR2`.
Pour le nom, `NOM=RS|NOM` prend le premier champ non vide : la raison sociale, sinon le nom.

1. Il faut un nom et au moins un code postal ou une ville. Sinon le débiteur est ignoré, sauf avec `NOM_SEUL=1`
   (déconseillé : on obtient trop d'homonymes dans toute la France).
2. Recherche : `GET /companies?countries=FR&name=<nom>&postCode=<cp>`, puis `&city=<ville>` si rien n'est trouvé.
   Le nom est envoyé sans accents et sans forme juridique (SARL, SAS, ETS…).
3. Chaque société trouvée reçoit une **note sur 100** :
   nom 60 (mots communs, nom contenu dans l'autre, fautes de frappe, nom commercial) + code postal 25
   (même département : 10) + ville 5 + rue et numéro 10, avec −5 si la société n'est pas active.
4. Décision :

| Résultat | Statut | Effet |
|---|---|---|
| note ≥ `SCORE_AUTO` (80) **et** au moins `ECART_MIN` (10) points devant une autre société (autre SIREN) | `AJOUTE` / `SIMULE` | le SIREN trouvé est relu (choix du siège), puis la société est mise en surveillance |
| note ≥ `SCORE_MIN` (55) | `A_VERIFIER` | rien n'est ajouté ; la proposition (CS_NOM, SIREN, CS_ID, adresse) et la 2ᵉ société sont dans `CsSuivi.dbf` |
| sinon | `INTROUVABLE` | la meilleure société est quand même citée dans MESSAGE |

Sans code postal, la note ne peut pas atteindre 80 : un débiteur identifié par sa seule ville part donc toujours
en `A_VERIFIER`.

**Traiter un `A_VERIFIER`** : contrôler la proposition (menu, choix 5), puis cliquer sur **Reporter le SIREN**
(dans la liste ou dans le détail). Après confirmation, le SIREN proposé est écrit dans `DebSiren.dbf` :

* la fiche est celle notée lors du traitement (`DEB_RECNO`) si son CA correspond, sinon la première fiche de ce CA
  sans SIREN, retrouvée par le tag d'index du CA ;
* un SIREN déjà renseigné n'est jamais écrasé ;
* la fiche est verrouillée le temps de l'écriture (si un autre programme l'utilise, rien n'est écrit) ;
* une ligne `REPORTE` est ajoutée au suivi : le débiteur sort de la liste. L'action est aussi notée dans le journal.

On peut aussi reporter le SIREN à la main dans `DebSiren.dbf`.

**Rejeter une proposition** (mauvaise société) : bouton **Rejeter**, dans la liste ou dans le détail. Après confirmation,
rien n'est écrit dans `DebSiren.dbf` ; une ligne `REJETE` (société et SIREN rejetés, date) est ajoutée au suivi et au
journal. Le débiteur sort de la liste et n'est plus recherché par son nom aux passages suivants (pour ne pas reproposer
la même société), sauf si son nom ou son adresse change dans `DebSiren.dbf`, ou si on lui saisit un SIREN. Au passage suivant,
le débiteur est traité comme un débiteur avec SIREN. En mode REEL, les `A_VERIFIER` et `INTROUVABLE` trouvés par nom
ne sont pas relancés à chaque passage (pour ne pas consommer de recherches). Ils le sont si le nom ou l'adresse du
débiteur change, ou si la ligne est supprimée de `CsSuivi.dbf`.

Les particuliers n'ont pas de SIREN : sans `FILTRE`, ils sont eux aussi recherchés par nom. Un particulier homonyme
d'une entreprise individuelle peut alors être proposé. Il vaut donc mieux renseigner `[CHAMPS] FILTRE`
(ex. `TYPEDEB=="P"`) pour ne garder que les professionnels.

## Récupérer les alertes

Trois possibilités, à combiner si besoin :

1. **Par e-mail** : renseigner `[PORTEFEUILLE] EMAILS=` avant la création des portefeuilles. Creditsafe envoie alors
   les alertes à ces adresses. On peut aussi le régler pour chaque portefeuille sur le site Creditsafe.
2. **Sur le site Creditsafe**, rubrique *Monitoring / Surveillance* : il y a un portefeuille par série.
3. **Par l'API, automatiquement** : `creditsafe ALERTES` (à planifier chaque nuit avec le Planificateur de tâches Windows).
   * Pour chaque portefeuille `DEB-xx` :
     `GET /monitoring/portfolios/{id}/notificationEvents?startDate=…&endDate=…&isProcessed=false&page=…&pageSize=100`
   * Les alertes sont écrites dans **`CsAlertes.dbf`** : NOTIF_ID, date, société, règle (RULECODE, LIBELLE),
     ancienne et nouvelle valeur, rattachées au **SIREN, à la série, au CA et au CODERELA** grâce à `CsSuivi.dbf`.
     Le programme ne crée pas de doublons (clé NOTIF_ID).
   * Avec `MARQUER_TRAITEES=1`, chaque alerte importée est marquée comme traitée chez Creditsafe
     (`PATCH …/notificationEvents/{id}` `{"isProcessed": true}`).

Les **règles d'alerte** (changement de score, de limite de crédit, procédure collective, radiation, changement
d'adresse, de dirigeant…) se choisissent par portefeuille et par pays (`/monitoring/portfolios/{id}/eventRules/FR`).
Le plus simple est de régler un portefeuille modèle sur le site, puis d'indiquer son id dans
`PORTEFEUILLE_MODELE_REGLES` : ses règles sont copiées vers chaque nouveau portefeuille.

## À vérifier dans la sandbox avant de passer en LIVE

La documentation `doc.creditsafe.com` n'a pas pu être consultée pendant l'écriture du programme. Les points suivants
sont donc à vérifier avec `SIMULATION=0`, `ENVIRONNEMENT=SANDBOX` et `MAX_DEBITEURS=10` :

* le nom exact des champs de réponse (`portfolioId`, `notificationEventId`, `ruleName`…). Le programme accepte
  plusieurs variantes, mais il faut contrôler `CsSuivi.dbf` et `CsAlertes.dbf` ;
* la numérotation des pages (à partir de 0 ou de 1). Le programme ne crée pas de doublons dans les deux cas ;
* le format attendu par le `PUT` des règles d'alerte (copie depuis le modèle) ;
* le nombre de sociétés que votre contrat autorise en surveillance.
