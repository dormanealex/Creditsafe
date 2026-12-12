/*
 * creditsafe.prg
 * Mise en surveillance automatique des debiteurs professionnels sur Creditsafe
 * (API Connect v1 - Global Monitoring) et recuperation des alertes.
 *
 * Utilisation :
 *    creditsafe                                   -> menu (toutes les fonctions)
 *    creditsafe MENU     [series] [fichier.ini]   -> menu
 *    creditsafe SURVEIL  [series] [fichier.ini]   -> met les debiteurs en surveillance
 *                                                    (par SIREN, ou par nom + adresse si pas de SIREN)
 *    creditsafe ALERTES  [fichier.ini]            -> recupere les alertes (notification events)
 *    creditsafe TEST     [fichier.ini]            -> teste l'authentification et liste les portefeuilles
 *    creditsafe RETIRER  [TOUT] SC                -> retire les surveillances des dossiers en etat S / Y / Z
 *                                                    (fichier des etats, lecture incrementale par UPDATED_AT)
 *
 *    [series] : series de debiteurs a traiter = 3 premiers caracteres du CA, separees par des virgules
 *               (ex. ABC,DEF ; TOUT = tout le fichier). Remplace [SELECTION] SERIES du fichier .ini.
 *               Ancienne forme acceptee : creditsafe SURVEIL fichier.ini
 *
 * Par defaut le fichier de parametres est creditsafe.ini (a cote de l'executable).
 *
 * Compilation (Windows) :  hbmk2 creditsafe.hbp
 */

#include "fileio.ch"
#include "dbstruct.ch"
#include "inkey.ch"
#include "hbgtinfo.ch"
#include "box.ch"
#include "button.ch"

REQUEST HB_CODEPAGE_FRWIN
REQUEST HB_CODEPAGE_FR850
REQUEST HB_CODEPAGE_FRISO
REQUEST SIXCDX
#if defined( __PLATFORM__WINDOWS )
   /* menu dans une fenetre Windows (GTWVT) ; SURVEIL / ALERTES / TEST restent en console (GTWIN) */
   REQUEST HB_GT_WVT
   REQUEST HB_GT_WIN_DEFAULT
#endif

#define CRLF  Chr( 13 ) + Chr( 10 )

STATIC s_hIni      := NIL
STATIC s_cIniFile  := ""
STATIC s_lAvertiDossier := .F.
STATIC s_cBaseUrl  := ""
STATIC s_cToken    := ""
STATIC s_nLog      := -1
STATIC s_lSimul    := .F.
STATIC s_lMenu     := .F.
STATIC s_hSession  := NIL      /* parametres modifies depuis le menu, pour la session seulement */
STATIC s_pFenetre  := NIL      /* fenetre GTWVT du menu */
STATIC s_lFermer   := .F.      /* clic sur la croix de la fenetre */
STATIC s_lSeriesArg := .F.     /* series donnees sur la ligne de commande (prioritaires) */
STATIC s_cMarqueSeries := ""   /* origine des series affichee dans le menu (derniere serie traitee) */
STATIC s_lToutRelire := .F.    /* RETIRER : relire tout le fichier des etats (argument TOUT, bouton du menu) */
STATIC s_hEtatsRec := NIL      /* SURVEIL : dossier -> enregistrement du fichier des etats (date de surveillance) */
STATIC s_cEtatsKo  := ""       /* SURVEIL : fichier des etats inutilisable pour la date de surveillance (motif) */

/* -------------------------------------------------------------------------- */

PROCEDURE Main( cMode, cArg2, cArg3, cArg4 )

   LOCAL cIni, cSeries := NIL, lValides := .T., cNomMode := "", aArgs := {}, c
   LOCAL cMsgIni := "", cErr := "", aMsg

   /* sans argument : menu. Les taches planifiees doivent indiquer le mode (SURVEIL, ALERTES) */
   hb_default( @cMode, "MENU" )
   cMode := Upper( AllTrim( cMode ) )
   /* mode d'utilisation (SC ou 11BIS) : mot-cle a n'importe quelle place ; "creditsafe SC" = menu en mode SC */
   IF EstNomMode( cMode )
      cNomMode := cMode
      cMode    := "MENU"
   ENDIF
   FOR EACH c IN { cArg2, cArg3, cArg4 }
      IF HB_ISSTRING( c ) .AND. ! Empty( c )
         IF EstNomMode( c )
            cNomMode := Upper( AllTrim( c ) )
         ELSE
            AAdd( aArgs, c )
         ENDIF
      ENDIF
   NEXT
   /* puis : series (ABC,DEF ou TOUT) et fichier .ini ; ancienne forme : fichier .ini en premier */
   IF Len( aArgs ) >= 1 .AND. EstListeSeries( aArgs[ 1 ] )
      cSeries := aArgs[ 1 ]
      cIni    := iif( Len( aArgs ) >= 2, aArgs[ 2 ], NIL )
   ELSEIF Len( aArgs ) >= 1
      cIni := aArgs[ 1 ]
      IF Len( aArgs ) >= 2 .AND. EstListeSeries( aArgs[ 2 ] )
         cSeries := aArgs[ 2 ]
      ENDIF
   ENDIF
   IF cIni == NIL
      cIni := IniDuMode( cNomMode )
      cMsgIni := MigreIni( cIni, @cErr )
      IF ! Empty( cErr )
         OutStd( "ERREUR : " + cErr + hb_eol() )
         RETURN
      ENDIF
   ENDIF

   SET DATE FRENCH
   SET CENTURY ON
   SET DELETED ON
   SET EXCLUSIVE OFF
   SET AUTOPEN ON
   rddSetDefault( "SIXCDX" )

   IF ! ChargeConfig( cIni, cNomMode == "SC" )
      RETURN
   ENDIF
   AppliqueConfig()
   aMsg := MigreFichiersTravail( @cErr )
   OuvreLog()
   IF ! Empty( cMsgIni )
      CsLog( cMsgIni )
   ENDIF
   AEval( aMsg, {| m | CsLog( m ) } )
   IF ! Empty( cErr )
      CsLog( "ERREUR : " + cErr )
      IF s_nLog != -1
         FClose( s_nLog )
      ENDIF
      RETURN
   ENDIF
   IF ! Empty( Cfg( "GENERAL", "DOSSIER", "" ) ) .AND. ! s_lAvertiDossier
      s_lAvertiDossier := .T.
      CsLog( "ATTENTION : [GENERAL] DOSSIER n'est plus utilise. Donnees : " + DossierDonnees() + ;
             " (DOSSIER_DONNEES) ; fichiers du programme : " + DossierTravail() + " (DOSSIER_TRAVAIL)" )
   ENDIF
   IF cSeries != NIL
      /* series de la ligne de commande : remplacent celles du .ini pour cette execution */
      ListeSeries( cSeries, @lValides )
      IF ! lValides
         CsLog( "ERREUR : series invalides sur la ligne de commande : " + cSeries + ;
                " (" + hb_ntos( LongSerie() ) + " lettres ou chiffres par serie, separees par des virgules, ou TOUT)" )
         IF s_nLog != -1
            FClose( s_nLog )
         ENDIF
         RETURN
      ENDIF
      CfgSession( "SELECTION", "SERIES", ChaineSeries( ListeSeries( cSeries ) ) )
      s_lSeriesArg := .T.
      /* RETIRER TOUT : relecture complete du fichier des etats */
      s_lToutRelire := ( Upper( AllTrim( cSeries ) ) == "TOUT" .OR. AllTrim( cSeries ) == "*" )
   ENDIF

   IF cMode == "MENU"
      s_lMenu := .T.
      MenuPrincipal()
   ELSE
      Execute( cMode )
   ENDIF

   IF s_nLog != -1
      FClose( s_nLog )
   ENDIF

   RETURN

/* Codepage, mode simulation et adresse de l'API d'apres les parametres */
STATIC PROCEDURE AppliqueConfig()

   hb_cdpSelect( Cfg( "GENERAL", "CODEPAGE", "FRWIN" ) )
   s_lSimul := Cfg( "GENERAL", "SIMULATION", "0" ) == "1"
   IF Upper( Cfg( "API", "ENVIRONNEMENT", "SANDBOX" ) ) == "LIVE"
      s_cBaseUrl := Cfg( "API", "URL_LIVE", "https://connect.creditsafe.com/v1" )
   ELSE
      s_cBaseUrl := Cfg( "API", "URL_SANDBOX", "https://connect.sandbox.creditsafe.com/v1" )
   ENDIF
   IF Right( s_cBaseUrl, 1 ) == "/"
      s_cBaseUrl := hb_StrShrink( s_cBaseUrl, 1 )
   ENDIF
   s_cToken := ""

   RETURN

/* Execute une fonction (SURVEIL, ALERTES, TEST) en la tracant dans le log */
STATIC PROCEDURE Execute( cMode )

   CsLog( "===== Debut " + cMode + " [mode " + NomMode() + "] - API " + s_cBaseUrl + iif( s_lSimul, " - MODE SIMULATION", "" ) + " =====" )

   DO CASE
   CASE cMode == "SURVEIL"
      MiseEnSurveillance()
      FermeEtatsMaj()
   CASE cMode == "ALERTES"
      RecupereAlertes()
   CASE cMode == "TEST"
      TestConnexion()
   CASE cMode == "RETIRER"
      RetireSurveillances()
   OTHERWISE
      CsLog( "Mode inconnu : " + cMode + "  (MENU, SURVEIL, ALERTES, RETIRER ou TEST)" )
   ENDCASE

   CsLog( "===== Fin " + cMode + " =====" )

   RETURN

/* ==========================================================================
 *  MENU
 * ========================================================================== */

#define COUL_MENU    "W+/B,N/W,,,W/B"
#define COUL_BOUTON  "N/W"
#define COUL_CHOIX   "N/BG"
/* positions relatives a la hauteur de l'ecran (43 lignes dans la fenetre, 25 en console) */
#define LIG_BOUTONS  ( MaxRow() - 1 )   /* ligne des boutons / messages en bas d'ecran */
#define LIG_LOG_FIN  ( MaxRow() - 3 )   /* derniere ligne de la zone de defilement du journal */

STATIC PROCEDURE MenuPrincipal()

   LOCAL nChoix := 1, lFin := .F., aItems, lRetrait

   OuvreFenetre()
   Set( _SET_EVENTMASK, HB_INKEY_ALL )
   SetColor( COUL_MENU )
   /* series de la derniere mise en surveillance lancee depuis le menu (sauf series en argument) */
   IF ! s_lSeriesArg
      RepriseEtat()
   ENDIF
   DO WHILE ! lFin .AND. ! s_lFermer
      CLS
      EnteteMenu()
      lRetrait := ! Empty( Cfg( "RETRAIT", "FICHIER_ETATS", "" ) )
      aItems := { "1. Series a traiter", ;
                  "2. Mettre en surveillance les debiteurs", ;
                  "3. Recuperer les alertes", ;
                  "4. Retirer les surveillances inutiles " + ;
                     iif( lRetrait, "(etat " + Cfg( "RETRAIT", "VALEURS", "S,Y,Z" ) + ")", "(mode SC)" ), ;
                  "5. Debiteurs a verifier (A_VERIFIER)", ;
                  "6. Societes sous surveillance", ;
                  "7. Bilan du fichier de suivi", ;
                  "J. Consulter le journal (Bloc-notes)", ;
                  "C. Configuration...", ;
                  "0. Quitter" }
      AideMenu( Len( aItems ) )
      nChoix := ChoixMenu( aItems, 11, Int( ( MaxCol() - 51 ) / 2 ), 52, nChoix, ;
                           { .T., .T., .T., lRetrait, .T., .T., .T., .T., .T., .T. } )

      DO CASE
      CASE nChoix == 0 .OR. nChoix == 10 .OR. s_lFermer
         lFin := .T.
         nChoix := 1
      CASE nChoix == 1
         SaisieSeries()
      CASE nChoix == 2
         IF s_lSimul .OR. Confirme( "Mode REEL" + iif( "SANDBOX" $ Upper( s_cBaseUrl ), " (sandbox)", " sur LIVE" ) + ;
                                    ", series : " + iif( Empty( Cfg( "SELECTION", "SERIES", "" ) ), "toutes", Cfg( "SELECTION", "SERIES", "" ) ) + ;
                                    ", maximum : " + iif( Val( Cfg( "GENERAL", "MAX_DEBITEURS", "0" ) ) > 0, Cfg( "GENERAL", "MAX_DEBITEURS", "0" ), "sans limite" ) + ;
                                    " : les societes seront ajoutees. Continuer ?" )
            LanceFonction( "SURVEIL" )
         ENDIF
      CASE nChoix == 3
         LanceFonction( "ALERTES" )
      CASE nChoix == 4
         ListeRetraits()
      CASE nChoix == 5
         ListeAVerifier()
      CASE nChoix == 6
         ListeSurveillance()
      CASE nChoix == 7
         BilanSuivi()
      CASE nChoix == 8
         OuvreBlocNotes( CheminTravail( Cfg( "GENERAL", "FICHIER_LOG", "creditsafe.log" ) ) )
      CASE nChoix == 9
         MenuConfiguration()
      ENDCASE
   ENDDO
   SetColor( "W/N" )
   CLS
   Set( _SET_EVENTMASK, INKEY_KEYBOARD )

   RETURN

/* Sous-menu Configuration : reglages de la session, test, parametres, changement de mode */
STATIC PROCEDURE MenuConfiguration()

   LOCAL nChoix := 1, lFin := .F., aItems

   DO WHILE ! lFin .AND. ! s_lFermer
      CLS
      EnteteMenu()
      @ 10, Int( ( MaxCol() - 51 ) / 2 ) SAY PadC( "CONFIGURATION", 52 ) COLOR "N/W"
      aItems := { "1. Passer en mode " + iif( s_lSimul, "REEL", "SIMULATION" ), ;
                  "2. Nombre maximum de debiteurs a traiter", ;
                  "3. Tester la connexion Creditsafe", ;
                  "4. Modifier les parametres (Bloc-notes)", ;
                  "M. Changer de mode (passer en " + iif( Upper( NomMode() ) == "SC", "11bis", "SC" ) + ")", ;
                  "0. Retour au menu principal" }
      AideMenu( Len( aItems ) )
      nChoix := ChoixMenu( aItems, 11, Int( ( MaxCol() - 51 ) / 2 ), 52, nChoix )

      DO CASE
      CASE nChoix == 0 .OR. nChoix == 6 .OR. s_lFermer
         lFin := .T.
      CASE nChoix == 1
         IF s_lSimul
            IF Confirme( "Passer en mode REEL (les societes seront vraiment ajoutees) ?" )
               CfgSession( "GENERAL", "SIMULATION", "0" )
            ENDIF
         ELSE
            CfgSession( "GENERAL", "SIMULATION", "1" )
         ENDIF
      CASE nChoix == 2
         SaisieMaxDebiteurs()
      CASE nChoix == 3
         LanceFonction( "TEST" )
      CASE nChoix == 4
         ModifieParametres()
      CASE nChoix == 5
         ChangeMode()
         lFin := .T.            /* retour au menu principal du nouveau mode */
      ENDCASE
   ENDDO

   RETURN

STATIC PROCEDURE AideMenu( nNb )

   @ 11 + nNb + 1, Int( ( MaxCol() - 51 ) / 2 ) SAY "Clic sur un choix, ou fleches + Entree, ou chiffre / lettre."

   RETURN

/* Liste de choix : clic gauche (ou survol pour se placer), fleches + Entree, ou premier caractere.
   aActif : choix utilisables (les autres sont grises et ignores). Renvoie le numero du choix, 0 si Echap ou clic droit. */
STATIC FUNCTION ChoixMenu( aItems, nLig, nCol, nLarg, nChoix, aActif )

   LOCAL nNb := Len( aItems ), nTouche, i, nAff := -1, cCar
   LOCAL bActif := {| n | aActif == NIL .OR. n > Len( aActif ) .OR. aActif[ n ] }

   IF ! Eval( bActif, nChoix )
      nChoix := AScan( aItems, {| c, n | HB_SYMBOL_UNUSED( c ), Eval( bActif, n ) } )
   ENDIF

   DO WHILE .T.
      IF nAff != nChoix
         DispBegin()
         FOR i := 1 TO nNb
            @ nLig + i - 1, nCol SAY PadR( " " + aItems[ i ], nLarg ) ;
              COLOR iif( i == nChoix, COUL_CHOIX, iif( Eval( bActif, i ), "W+/B", "N+/B" ) )
         NEXT
         DispEnd()
         nAff := nChoix
      ENDIF
      nTouche := Inkey( 0, INKEY_ALL )
      DO CASE
      CASE nTouche == K_MOUSEMOVE .OR. nTouche == K_LBUTTONDOWN .OR. nTouche == K_LDBLCLK
         i := MRow() - nLig + 1
         IF i >= 1 .AND. i <= nNb .AND. MCol() >= nCol .AND. MCol() < nCol + nLarg .AND. Eval( bActif, i )
            nChoix := i
            IF nTouche != K_MOUSEMOVE
               RETURN nChoix
            ENDIF
         ENDIF
      CASE nTouche == HB_K_CLOSE
         s_lFermer := .T.
         RETURN 0
      CASE nTouche == K_RBUTTONDOWN .OR. nTouche == K_ESC
         RETURN 0
      CASE nTouche == K_UP
         i := nChoix
         DO WHILE ( nChoix := iif( nChoix > 1, nChoix - 1, nNb ) ) != i .AND. ! Eval( bActif, nChoix )
         ENDDO
      CASE nTouche == K_DOWN
         i := nChoix
         DO WHILE ( nChoix := iif( nChoix < nNb, nChoix + 1, 1 ) ) != i .AND. ! Eval( bActif, nChoix )
         ENDDO
      CASE nTouche == K_HOME
         nChoix := AScan( aItems, {| c, n | HB_SYMBOL_UNUSED( c ), Eval( bActif, n ) } )
      CASE nTouche == K_END
         nChoix := nNb
      CASE nTouche == K_ENTER
         RETURN nChoix
      CASE nTouche >= 32 .AND. nTouche <= 255
         cCar := Upper( Chr( nTouche ) )
         i := AScan( aItems, {| c | Upper( Left( c, 1 ) ) == cCar } )
         IF i > 0 .AND. Eval( bActif, i )
            RETURN i
         ENDIF
      ENDCASE
   ENDDO

   RETURN 0

/* Message et boutons cliquables en bas d'ecran. Renvoie le numero du bouton, 0 si Echap.
   aTouches : touche de chaque bouton (ex. { "O", "N" }) ; NIL = n'importe quelle touche choisit le bouton 1.
   nDefaut  : bouton choisi par Entree. */
STATIC FUNCTION Boutons( cMsg, aBoutons, aTouches, nDefaut )

   LOCAL aPos, i, nTouche, c, cCoul := SetColor()

   hb_default( @nDefaut, 1 )
   @ LIG_BOUTONS, 0 CLEAR TO LIG_BOUTONS + 1, MaxCol()
   @ LIG_BOUTONS, 2 SAY Left( cMsg, MaxCol() - 3 )
   aPos := DessineBoutons( aBoutons, LIG_BOUTONS + 1 )
   CLEAR TYPEAHEAD
   DO WHILE .T.
      nTouche := Inkey( 0, INKEY_KEYBOARD + INKEY_LDOWN + HB_INKEY_GTEVENT )
      DO CASE
      CASE nTouche == HB_K_CLOSE
         s_lFermer := .T.
         i := 0
         EXIT
      CASE nTouche == K_LBUTTONDOWN .OR. nTouche == K_LDBLCLK
         IF ( i := BoutonClique( aBoutons, aPos, LIG_BOUTONS + 1 ) ) > 0
            EXIT
         ENDIF
      CASE nTouche >= 1000     /* autres evenements (focus, redimensionnement...) */
         LOOP
      CASE aTouches == NIL
         i := 1
         EXIT
      CASE nTouche == K_ESC
         i := 0
         EXIT
      CASE nTouche == K_ENTER
         i := nDefaut
         EXIT
      CASE nTouche >= 32 .AND. nTouche <= 255
         c := Upper( Chr( nTouche ) )
         i := AScan( aTouches, {| t | t == c } )
         IF i > 0
            EXIT
         ENDIF
      ENDCASE
   ENDDO
   SetColor( cCoul )
   @ LIG_BOUTONS, 0 CLEAR TO LIG_BOUTONS + 1, MaxCol()

   RETURN i

/* Dessine une rangee de boutons a partir de la colonne 2 ; renvoie la colonne de chaque bouton */
STATIC FUNCTION DessineBoutons( aBoutons, nLig )

   LOCAL aPos := {}, nCol := 2, c

   FOR EACH c IN aBoutons
      AAdd( aPos, nCol )
      @ nLig, nCol SAY " " + c + " " COLOR COUL_BOUTON
      nCol += Len( c ) + 4
   NEXT

   RETURN aPos

/* Numero du bouton sous la souris (0 si aucun) */
STATIC FUNCTION BoutonClique( aBoutons, aPos, nLig )

   LOCAL i

   IF MRow() == nLig
      FOR i := 1 TO Len( aBoutons )
         IF MCol() >= aPos[ i ] .AND. MCol() < aPos[ i ] + Len( aBoutons[ i ] ) + 2
            RETURN i
         ENDIF
      NEXT
   ENDIF

   RETURN 0

/* Attend un clic sur le bouton ou une touche */
STATIC PROCEDURE Attente( cMsg, cBouton )

   Boutons( cMsg, { cBouton } )

   RETURN

STATIC PROCEDURE EnteteMenu()

   LOCAL nMax := Val( Cfg( "GENERAL", "MAX_DEBITEURS", "0" ) )

   @ 1, 2 SAY "CREDITSAFE - Surveillance des debiteurs professionnels"
   @ 1, MaxCol() - 14 SAY PadC( "MODE " + Upper( NomMode() ), 13 ) COLOR "N/BG"
   @ 2, 2 SAY Replicate( "-", MaxCol() - 3 )
   @ 3, 2 SAY "Parametres    : " + Left( s_cIniFile, 60 )
   @ 4, 2 SAY "Debiteurs     : " + Left( CheminDonnees( Cfg( "GENERAL", "FICHIER_DEBITEURS", "DebSiren.dbf" ) ), 60 )
   @ 5, 2 SAY "Environnement : " + Upper( Cfg( "API", "ENVIRONNEMENT", "SANDBOX" ) ) + "  (" + s_cBaseUrl + ")"
   @ 6, 2 SAY "Mode          : " + iif( s_lSimul, "SIMULATION (rien n'est cree chez Creditsafe)", "REEL (les societes sont ajoutees)" ) + ;
              MarqueSession( "GENERAL", "SIMULATION" )
   @ 7, 2 SAY "Max debiteurs : " + iif( nMax > 0, hb_ntos( nMax ), "sans limite" ) + MarqueSession( "GENERAL", "MAX_DEBITEURS" )
   @ 8, 2 SAY "Series        : " + iif( Empty( ListeSeries( Cfg( "SELECTION", "SERIES", "" ) ) ), "toutes (tout le fichier)", ;
                                        ChaineSeries( ListeSeries( Cfg( "SELECTION", "SERIES", "" ) ) ) ) + ;
              MarqueSession( "SELECTION", "SERIES" )
   @ 9, 2 SAY Replicate( "-", MaxCol() - 3 )

   RETURN

/* "(session)" si le parametre a ete modifie depuis le menu */
STATIC FUNCTION MarqueSession( cSection, cCle )

   IF Upper( cSection + "|" + cCle ) == "SELECTION|SERIES" .AND. ! Empty( s_cMarqueSeries )
      RETURN "  [" + s_cMarqueSeries + "]"
   ENDIF

   RETURN iif( HB_ISHASH( s_hSession ) .AND. hb_HHasKey( s_hSession, Upper( cSection + "|" + cCle ) ), ;
               "  [modifie pour cette session]", "" )

/* ==========================================================================
 *  DERNIERES SERIES TRAITEES (fichier <parametres>.etat, a cote du .ini)
 *  Enregistrees a chaque mise en surveillance lancee depuis le menu, reprises a
 *  l'ouverture suivante du menu. Les lancements en ligne de commande (taches planifiees)
 *  n'en tiennent pas compte et ne les modifient pas.
 * ========================================================================== */
STATIC FUNCTION FichierEtat()
   RETURN CheminTravail( hb_FNameName( s_cIniFile ) + ".etat" )

STATIC PROCEDURE SauveEtat( cSeries )

   LOCAL cDate := DToC( Date() ) + " " + Left( Time(), 5 )

   IF EcritEtat( "MENU", { "SERIES" => cSeries, "DATE" => cDate } )
      s_cMarqueSeries := "derniere serie traitee le " + cDate
   ELSE
      CsLog( "ATTENTION : impossible d'enregistrer les series dans " + FichierEtat(), .F. )
   ENDIF

   RETURN

/* Lit une section du fichier d'etat (hash vide si absente) */
STATIC FUNCTION LitEtat( cSection )

   LOCAL hEtat, hSec

   IF hb_FileExists( FichierEtat() )
      hEtat := hb_iniRead( FichierEtat(), .F. )
      hSec  := iif( HB_ISHASH( hEtat ), HGetCI( hEtat, cSection ), NIL )
      IF HB_ISHASH( hSec )
         RETURN hSec
      ENDIF
   ENDIF

   RETURN { => }

/* Ecrit une section du fichier d'etat en conservant les autres (MENU : dernieres series ; RETRAIT : reprise) */
STATIC FUNCTION EcritEtat( cSection, hVal )

   LOCAL aSections := { "MENU", "RETRAIT" }, cTxt, c, hSec, k

   cTxt := "; Etat de creditsafe (fichier genere par le programme, inutile de le modifier)" + CRLF
   FOR EACH c IN aSections
      hSec := iif( c == cSection, hVal, LitEtat( c ) )
      IF ! Empty( hSec )
         cTxt += "[" + c + "]" + CRLF
         FOR EACH k IN hb_HKeys( hSec )
            cTxt += k + "=" + ToS( hSec[ k ] ) + CRLF
         NEXT
      ENDIF
   NEXT

   RETURN hb_MemoWrit( FichierEtat(), cTxt )

STATIC PROCEDURE RepriseEtat()

   LOCAL hSec := LitEtat( "MENU" ), cSeries, cDate, lValides := .T.

   IF Empty( hSec )
      RETURN
   ENDIF
   cSeries := HGetCI( hSec, "SERIES" )
   cDate   := HGetCI( hSec, "DATE" )
   IF ! HB_ISSTRING( cSeries )
      RETURN
   ENDIF
   ListeSeries( cSeries, @lValides )
   IF lValides
      CfgSession( "SELECTION", "SERIES", ChaineSeries( ListeSeries( cSeries ) ) )
      s_cMarqueSeries := "derniere serie traitee" + iif( HB_ISSTRING( cDate ) .AND. ! Empty( cDate ), " le " + AllTrim( cDate ), "" )
   ENDIF

   RETURN

/* Lance une fonction depuis le menu : le journal defile en haut, bouton Arreter en bas */
STATIC PROCEDURE LanceFonction( cMode )

   SetColor( "W/N" )
   CLS
   @ LIG_BOUTONS, 2 SAY " Arreter " COLOR COUL_BOUTON
   @ LIG_BOUTONS, 13 SAY "(ou touche Echap) : arret propre apres le debiteur en cours"
   Execute( cMode )
   IF cMode == "SURVEIL"
      /* series retenues pour les prochaines sessions du menu */
      SauveEtat( ChaineSeries( ListeSeries( Cfg( "SELECTION", "SERIES", "" ) ) ) )
   ENDIF
   IF ! s_lFermer
      Attente( "Termine.", "Retour au menu" )
   ENDIF
   SetColor( COUL_MENU )

   RETURN

STATIC FUNCTION Confirme( cMsg )
   RETURN Boutons( cMsg, { "Oui", "Non" }, { "O", "N" }, 2 ) == 1

/* Series a traiter pour la session (le fichier .ini n'est pas modifie) */
STATIC PROCEDURE SaisieSeries()

   LOCAL cSer := PadR( ChaineSeries( ListeSeries( Cfg( "SELECTION", "SERIES", "" ) ) ), 60 )
   LOCAL GetList := {}

   @ LIG_BOUTONS, 0 CLEAR TO LIG_BOUTONS + 1, MaxCol()
   @ LIG_BOUTONS, 2 SAY "Series a traiter : " + hb_ntos( LongSerie() ) + " premiers caracteres de " + ChampSerie() + ;
                        ", separees par des virgules. Vide = tout le fichier."
   @ LIG_BOUTONS + 1, 2 SAY "Series :" GET cSer PICTURE "@!" VALID SeriesSaisieOK( cSer )
   READ
   IF LastKey() != K_ESC
      CfgSession( "SELECTION", "SERIES", ChaineSeries( ListeSeries( cSer ) ) )
      s_cMarqueSeries := ""
   ENDIF

   RETURN

STATIC FUNCTION SeriesSaisieOK( cSer )

   LOCAL lValides := .T.

   ListeSeries( cSer, @lValides )
   IF ! lValides
      @ LIG_BOUTONS, 0 CLEAR TO LIG_BOUTONS, MaxCol()
      @ LIG_BOUTONS, 2 SAY "Series invalides : " + hb_ntos( LongSerie() ) + " lettres ou chiffres par serie, separees par des virgules." COLOR "GR+/B"
   ENDIF

   RETURN lValides

/* Nombre maximum de debiteurs : boutons pour les valeurs courantes, saisie pour une autre valeur */
STATIC PROCEDURE SaisieMaxDebiteurs()

   LOCAL nMax := Val( Cfg( "GENERAL", "MAX_DEBITEURS", "0" ) )
   LOCAL aVal := { 10, 50, 100, 0 }, nBouton
   LOCAL GetList := {}

   nBouton := Boutons( "Nombre maximum de debiteurs a traiter (actuellement : " + ;
                       iif( nMax > 0, hb_ntos( nMax ), "sans limite" ) + ")", ;
                       { "10", "50", "100", "Sans limite", "Autre...", "Annuler" }, ;
                       { "", "", "", "S", "A", "N" }, 6 )
   DO CASE
   CASE nBouton >= 1 .AND. nBouton <= 4
      CfgSession( "GENERAL", "MAX_DEBITEURS", hb_ntos( aVal[ nBouton ] ) )
   CASE nBouton == 5
      @ LIG_BOUTONS, 0 CLEAR TO LIG_BOUTONS + 1, MaxCol()
      @ LIG_BOUTONS, 2 SAY "Nombre maximum de debiteurs (0 = sans limite) :" GET nMax PICTURE "999999" VALID nMax >= 0
      READ
      IF LastKey() != K_ESC
         CfgSession( "GENERAL", "MAX_DEBITEURS", hb_ntos( nMax ) )
      ENDIF
   ENDCASE

   RETURN

/* Ouvre les parametres dans le Bloc-notes, puis les recharge */
STATIC PROCEDURE ModifieParametres()

   IF ! OuvreBlocNotes( s_cIniFile )
      RETURN
   ENDIF
   IF Boutons( "Enregistrez et fermez le Bloc-notes, puis rechargez les parametres.", ;
               { "Recharger", "Annuler" }, { "R", "A" }, 1 ) != 1
      RETURN
   ENDIF
   IF ChargeConfig( s_cIniFile )
      s_hSession := NIL
      s_cMarqueSeries := ""
      AppliqueConfig()
      CsLog( "Parametres recharges depuis " + s_cIniFile, .F. )
      IF ! s_lSeriesArg
         RepriseEtat()
      ENDIF
   ENDIF

   RETURN

STATIC FUNCTION OuvreBlocNotes( cFic )

   IF hb_FileExists( cFic )
      hb_run( 'start "" notepad.exe "' + cFic + '"' )
      RETURN .T.
   ENDIF
   Attente( "Fichier introuvable : " + cFic, "OK" )

   RETURN .F.

/* Modifie un parametre pour la session (le fichier .ini n'est pas modifie) */
STATIC PROCEDURE CfgSession( cSection, cCle, cVal )

   LOCAL hSec := HGetCI( s_hIni, cSection ), k

   IF ! HB_ISHASH( hSec )
      hSec := { => }
      s_hIni[ cSection ] := hSec
   ENDIF
   FOR EACH k IN hb_HKeys( hSec )
      IF HB_ISSTRING( k ) .AND. Lower( k ) == Lower( cCle )
         cCle := k
         EXIT
      ENDIF
   NEXT
   hSec[ cCle ] := cVal
   IF ! HB_ISHASH( s_hSession )
      s_hSession := { => }
   ENDIF
   s_hSession[ Upper( cSection + "|" + cCle ) ] := cVal
   AppliqueConfig()
   CsLog( "Parametre modifie pour la session : [" + cSection + "] " + cCle + "=" + cVal, .F. )

   RETURN

/* ==========================================================================
 *  DEBITEURS A VERIFIER
 *  Derniere ligne de chaque debiteur (par mode) dont le statut est A_VERIFIER.
 *  Liste a la souris (clic = detail, molette = defilement), detail avec copie du SIREN.
 * ========================================================================== */
#define LV_HAUT      3           /* premiere ligne du TBrowse (dans le cadre) */
#define LV_BAS       ( MaxRow() - 5 )   /* derniere ligne du TBrowse */
#define LV_BARRE     10          /* cases de la barre de confiance dans la liste */
#define LV_CONF      ( 4 + LV_BARRE )   /* colonne Confiance : note (3) + espace + barre */
#define COUL_FOND    "W/B"
#define COUL_TITRE   "N/BG"
/* TBrowse : 1 normal, 2 ligne choisie, 3 note faible, 4 simulation */
#define COUL_LISTE   "W+/B,N/BG,GR+/B,BG/B"

STATIC PROCEDURE ListeAVerifier()

   LOCAL aListe, nPos := 1, oB, nTouche, aPos, lFin := .F., cMsg := "", lRelire := .T., lFond := .T.
   /* libelles courts si l'ecran fait moins de 132 colonnes (repli console) */
   LOCAL aBoutons := iif( MaxCol() >= 131, ;
                          { "Detail", "Reporter le SIREN", "Rejeter", "Copier le SIREN", "Actualiser", "Retour au menu" }, ;
                          { "Detail", "Reporter", "Rejeter", "Copier", "Actualiser", "Menu" } )
   LOCAL nDet
   LOCAL nGarde := 0
   LOCAL nNoteMin := Val( Cfg( "RECHERCHE", "SCORE_AUTO", "80" ) ) - 15

   DO WHILE ! lFin .AND. ! s_lFermer
      IF lRelire
         aListe := LitAVerifier( @cMsg )
         nPos := 1
         oB := NavigateurAVerifier( aListe, @nPos, nNoteMin )
         /* apres un report : on revient a peu pres a la meme place dans la liste */
         IF oB != NIL .AND. nGarde > 1
            oB:forceStable()
            DO WHILE nPos < Min( nGarde, Len( aListe ) ) .AND. ! oB:hitBottom
               oB:down()
               oB:forceStable()
            ENDDO
         ENDIF
         nGarde := 0
         lRelire := .F.
         lFond := .T.
      ENDIF

      /* anti-scintillement : le fond (titre, cadre, boutons) n'est redessine que si necessaire,
         le TBrowse ne redessine que les lignes modifiees, et tout s'affiche en une fois */
      DispBegin()
      IF lFond
         EcranAVerifier( aListe, cMsg )
         aPos := DessineBoutons( aBoutons, LIG_BOUTONS + 1 )
         IF oB != NIL
            oB:refreshAll()
         ENDIF
         lFond := .F.
      ENDIF
      IF oB != NIL
         oB:forceStable()
         oB:colorRect( { oB:rowPos, 1, oB:rowPos, oB:colCount }, { 2, 2 } )
         BarresListe( oB, aListe, nPos )
         @ LV_BAS + 2, 2 SAY PadR( "Ligne " + hb_ntos( nPos ) + " / " + hb_ntos( Len( aListe ) ), 20 ) COLOR COUL_FOND
      ENDIF
      DispEnd()

      nTouche := Inkey( 0, iif( oB == NIL, INKEY_KEYBOARD + INKEY_LDOWN + HB_INKEY_GTEVENT, HB_INKEY_ALL ) )

      DO CASE
      CASE nTouche == HB_K_CLOSE
         s_lFermer := .T.
      CASE nTouche == K_ESC .OR. nTouche == K_RBUTTONDOWN
         lFin := .T.
      CASE nTouche == K_ENTER
         IF oB != NIL
            nDet := nPos
            IF DetailAVerifier( aListe, @nDet ) .OR. nDet != nPos
               nGarde  := nDet         /* la liste se replace sur le dernier debiteur consulte */
               lRelire := .T.
            ENDIF
            lFond := .T.
         ENDIF
      CASE nTouche == K_LBUTTONDOWN .OR. nTouche == K_LDBLCLK
         IF oB != NIL .AND. LigneSouris( oB, Len( aListe ), @nPos )
            /* clic sur une ligne : on s'y place et on ouvre le detail */
            oB:forceStable()
            nDet := nPos
            IF DetailAVerifier( aListe, @nDet ) .OR. nDet != nPos
               nGarde  := nDet
               lRelire := .T.
            ENDIF
            lFond := .T.
         ELSE
            SWITCH BoutonClique( aBoutons, aPos, LIG_BOUTONS + 1 )
            CASE 1
               IF oB != NIL
                  nDet := nPos
                  IF DetailAVerifier( aListe, @nDet ) .OR. nDet != nPos
                     nGarde  := nDet
                     lRelire := .T.
                  ENDIF
                  lFond := .T.
               ENDIF
               EXIT
            CASE 2
               IF oB != NIL
                  IF ReporteSiren( aListe[ nPos ] )
                     nGarde  := nPos
                     lRelire := .T.
                  ENDIF
                  lFond := .T.          /* les messages ont efface les boutons */
               ENDIF
               EXIT
            CASE 3
               IF oB != NIL
                  IF RejetteProposition( aListe[ nPos ] )
                     nGarde  := nPos
                     lRelire := .T.
                  ENDIF
                  lFond := .T.
               ENDIF
               EXIT
            CASE 4
               IF oB != NIL
                  CopieSiren( aListe[ nPos ] )
                  lFond := .T.
               ENDIF
               EXIT
            CASE 5
               lRelire := .T.
               EXIT
            CASE 6
               lFin := .T.
               EXIT
            ENDSWITCH
         ENDIF
      CASE nTouche == K_MOUSEMOVE
         /* survol : la ligne sous la souris devient la ligne choisie (rien a faire si elle l'est deja) */
         IF oB != NIL
            LigneSouris( oB, Len( aListe ), @nPos )
         ENDIF
      CASE oB != NIL .AND. nTouche < 1000 .OR. nTouche == K_MWFORWARD .OR. nTouche == K_MWBACKWARD
         /* fleches, PgUp/PgDn, Debut/Fin, molette : gestion standard du TBrowse */
         IF oB != NIL
            oB:refreshCurrent()
            oB:applyKey( nTouche )
         ENDIF
      ENDCASE
   ENDDO
   SetColor( COUL_MENU )

   RETURN

/* Ligne de la liste sous la souris (toute la largeur, separateurs compris) :
   devient la ligne courante. Renvoie .F. si la souris n'est pas sur une ligne de donnees. */
STATIC FUNCTION LigneSouris( oB, nNb, nPos )

   LOCAL nPremiere := oB:nBottom - oB:rowCount + 1, nLig, nIndex, nEcart

   IF MRow() < nPremiere .OR. MRow() > oB:nBottom .OR. MCol() < oB:nLeft .OR. MCol() > oB:nRight
      RETURN .F.
   ENDIF
   nLig   := MRow() - nPremiere + 1
   nIndex := nPos - oB:rowPos + nLig
   IF nIndex < 1 .OR. nIndex > nNb
      RETURN .F.
   ENDIF
   /* deplacement par le TBrowse lui-meme (comme TBMouse) : le pointeur nPos suit.
      Modifier nPos et rowPos directement faisait sauter 2 lignes au reaffichage.
      Les deplacements s'accumulent et sont affiches en une fois par l'appelant (anti-scintillement) ;
      l'ecart est borne par la verification de nIndex ci-dessus. */
   nEcart := nLig - oB:rowPos
   IF nEcart != 0
      oB:refreshCurrent()           /* l'ancienne ligne perdra sa surbrillance */
      DO WHILE nEcart > 0
         oB:down()
         nEcart--
      ENDDO
      DO WHILE nEcart < 0
         oB:up()
         nEcart++
      ENDDO
   ENDIF

   RETURN .T.

/* Fond, titre et cadre de la liste */
STATIC PROCEDURE EcranAVerifier( aListe, cMsg )

   SetColor( COUL_FOND )
   CLS
   @ 0, 0 SAY PadC( "DEBITEURS A VERIFIER (" + hb_ntos( Len( aListe ) ) + ")", MaxCol() + 1 ) COLOR COUL_TITRE
   LegendeConfiance( 1, 2 )
   @ 1, Col() + 4 SAY "En cyan :"
   @ 1, Col() + 1 SAY "simulation" COLOR "BG/B"
   DispBox( LV_HAUT - 1, 0, LV_BAS + 1, MaxCol(), B_DOUBLE_SINGLE + " ", "W+/B" )
   IF Empty( aListe )
      @ LV_HAUT + 2, 4 SAY "Aucun debiteur A_VERIFIER dans le fichier de suivi." + iif( Empty( cMsg ), "", "  " + cMsg )
   ELSE
      @ LV_BAS + 2, 24 SAY "Clic : detail.  Molette, fleches, PgUp/PgDn : defiler."
   ENDIF

   RETURN

/* TBrowse sur le tableau des A_VERIFIER (NIL si la liste est vide) */
STATIC FUNCTION NavigateurAVerifier( aListe, nPos, nNoteMin )

   LOCAL oB, oC, bCoul, aCols, aC, nLibre

   IF Empty( aListe )
      RETURN NIL
   ENDIF
   oB := TBrowseNew( LV_HAUT, 1, LV_BAS, MaxCol() - 1 )
   oB:colorSpec     := COUL_LISTE
   oB:headSep       := Chr( 205 ) + Chr( 209 ) + Chr( 205 )   /* traits doubles (caracteres boite) */
   oB:colSep        := " " + Chr( 179 ) + " "
   oB:autoLite      := .F.                                       /* surbrillance de la ligne entiere */
   oB:goTopBlock    := {|| nPos := 1 }
   oB:goBottomBlock := {|| nPos := Len( aListe ) }
   oB:skipBlock     := {| n | n := Max( 1 - nPos, Min( Len( aListe ) - nPos, n ) ), nPos += n, n }

   HB_SYMBOL_UNUSED( nNoteMin )
   bCoul := {|| iif( aListe[ nPos ][ "MODE" ] == "REEL", { 1, 2 }, { 4, 2 } ) }      /* simulation en cyan */

   /* colonnes : { titre, champ, largeur }, separateurs de 3 caracteres. Les largeurs remplissent
      exactement la largeur utile (sinon le TBrowse repartit l'espace et la barre serait decalee) :
      la largeur de "Societe proposee" (0 ci-dessous) est calculee.
      Derniere colonne : Confiance = note (3) + espace + barre de LV_BARRE cases, dessinee par BarresListe(). */
   IF MaxCol() >= 131
      aCols := { { LibCA(), "CA", LargeurCA( aListe ) }, { "Debiteur", "NOM_DEB", 22 }, { "CP", "CP_DEB", 5 }, { "Ville", "VILLE_DEB", 14 }, ;
                 { "Societe proposee", "CS_NOM", 0 }, { "Ville societe", "CS_VILLE", 14 }, { "SIREN", "SIREN", 9 } }
   ELSE
      aCols := { { LibCA(), "CA", LargeurCA( aListe ) }, { "Debiteur", "NOM_DEB", 14 }, { "CP", "CP_DEB", 5 }, ;
                 { "Societe proposee", "CS_NOM", 0 }, { "SIREN", "SIREN", 9 } }
   ENDIF
   nLibre := ( oB:nRight - oB:nLeft + 1 ) - ( LV_CONF + Len( aCols ) * 3 )
   AEval( aCols, {| a | nLibre -= a[ 3 ] } )
   FOR EACH aC IN aCols
      IF aC[ 3 ] == 0
         aC[ 3 ] := Max( 8, nLibre )
      ENDIF
      oC := TBColumnNew( aC[ 1 ], ColonneAV( aListe, @nPos, aC[ 2 ], aC[ 3 ] ) )
      oC:width      := aC[ 3 ]
      oC:colorBlock := bCoul
      oB:addColumn( oC )
   NEXT
   oC := TBColumnNew( "Confiance", {|| Str( NoteAV( aListe[ nPos ] ), 3 ) + Space( LV_CONF - 3 ) } )
   oC:width      := LV_CONF
   oC:colorBlock := bCoul
   oB:addColumn( oC )

   RETURN oB

/* Barres de confiance de la liste, dessinees par-dessus la colonne Confiance (derniere colonne)
   de chaque ligne visible ; la ligne choisie garde son fond. */
STATIC PROCEDURE BarresListe( oB, aListe, nPos )

   LOCAL nPremiere := oB:nBottom - oB:rowCount + 1, nCol := oB:nRight - LV_CONF + 1 + 4, r, nInd

   FOR r := 1 TO oB:rowCount
      nInd := nPos - oB:rowPos + r
      IF nInd >= 1 .AND. nInd <= Len( aListe )
         BarreConfiance( nPremiere + r - 1, nCol, NoteAV( aListe[ nInd ] ), LV_BARRE, iif( r == oB:rowPos, "BG", "B" ) )
      ENDIF
   NEXT

   RETURN

/* Legende des couleurs de confiance */
STATIC PROCEDURE LegendeConfiance( nLig, nCol )

   LOCAL nAuto := Val( Cfg( "RECHERCHE", "SCORE_AUTO", "80" ) )

   /* hb_DispOutAtBox() ne deplace pas le curseur : on avance la colonne a la main */
   @ nLig, nCol SAY "Confiance (note sur 100) :"
   nCol := Col() + 1
   hb_DispOutAtBox( nLig, nCol, Replicate( Chr( 219 ), 2 ), "G+/B" )
   @ nLig, nCol + 3 SAY "forte >= " + hb_ntos( nAuto )
   nCol := Col() + 3
   hb_DispOutAtBox( nLig, nCol, Replicate( Chr( 219 ), 2 ), "GR+/B" )
   @ nLig, nCol + 3 SAY "moyenne " + hb_ntos( nAuto - 15 ) + "-" + hb_ntos( nAuto - 1 )
   nCol := Col() + 3
   hb_DispOutAtBox( nLig, nCol, Replicate( Chr( 219 ), 2 ), "R+/B" )
   @ nLig, nCol + 3 SAY "faible < " + hb_ntos( nAuto - 15 )

   RETURN

/* Niveau de confiance d'une note : 3 forte (>= SCORE_AUTO), 2 moyenne (>= SCORE_AUTO - 15), 1 faible */
STATIC FUNCTION NiveauConfiance( nScore )

   LOCAL nAuto := Val( Cfg( "RECHERCHE", "SCORE_AUTO", "80" ) )

   RETURN iif( nScore >= nAuto, 3, iif( nScore >= nAuto - 15, 2, 1 ) )

STATIC FUNCTION CouleurConfiance( nScore )
   RETURN { "R+", "GR+", "G+" }[ NiveauConfiance( nScore ) ]

STATIC FUNCTION LibelleConfiance( nScore )
   RETURN { "FAIBLE", "MOYENNE", "FORTE" }[ NiveauConfiance( nScore ) ]

/* Barre de confiance : nLarg cases, pleines (couleur du niveau) a proportion de la note sur 100,
   le reste en gris. Caracteres "boite" (bloc plein et grise), affiches par hb_DispOutAtBox(). */
STATIC PROCEDURE BarreConfiance( nLig, nCol, nScore, nLarg, cFond )

   LOCAL nPlein := Max( 0, Min( nLarg, Round( nScore * nLarg / 100, 0 ) ) )

   hb_DispOutAtBox( nLig, nCol, Replicate( Chr( 219 ), nPlein ), CouleurConfiance( nScore ) + "/" + cFond )
   hb_DispOutAtBox( nLig, nCol + nPlein, Replicate( Chr( 176 ), nLarg - nPlein ), "N+/" + cFond )

   RETURN

/* Bloc d'une colonne texte (fonction a part : chaque bloc garde son propre champ) */
STATIC FUNCTION ColonneAV( aListe, nPos, cChamp, nLarg )
   RETURN {|| PadR( aListe[ nPos ][ cChamp ], nLarg ) }

STATIC FUNCTION NoteAV( h )
   RETURN iif( HB_ISNUMERIC( h[ "SCORE" ] ), h[ "SCORE" ], 0 )

/* ==========================================================================
 *  RETRAIT DES SURVEILLANCES INUTILES (mode SC : etat S / Y / Z dans SCDEB2.DBF)
 *  - lecture incrementale du fichier des etats : seulement les fiches dont UPDATED_AT
 *    (texte AAAAMMJJ_HHMMSS) est >= a la position enregistree dans le fichier d'etat ([RETRAIT]) ;
 *  - les surveillances a retirer viennent du suivi (derniere ligne AJOUTE / DEJA, mode REEL,
 *    avec l'identifiant du portefeuille et de la societe) : une requete DELETE par societe ;
 *  - trace : ligne RETIRE dans le suivi et dans le journal ;
 *  - la position n'avance que sur ce qui a ete traite sans erreur.
 * ========================================================================== */

/* Ouvre le fichier des etats (alias ETATS). Renvoie .F. s'il est absent ou illisible. */
STATIC FUNCTION OuvreEtats()

   LOCAL cFic := CheminDonnees( Cfg( "RETRAIT", "FICHIER_ETATS", "" ) ), lOk := .T.

   IF Empty( Cfg( "RETRAIT", "FICHIER_ETATS", "" ) ) .OR. ! hb_FileExists( cFic )
      RETURN .F.
   ENDIF
   BEGIN SEQUENCE WITH {| e | Break( e ) }
      dbUseArea( .T., "SIXCDX", cFic, "ETATS", .T., .T., CdpDbf() )
   RECOVER
      lOk := .F.
   END SEQUENCE

   RETURN lOk

STATIC FUNCTION ValeursRetrait()

   LOCAL aVal := {}, c

   FOR EACH c IN hb_ATokens( StrTran( Cfg( "RETRAIT", "VALEURS", "S,Y,Z" ), ";", "," ), "," )
      IF ! Empty( c )
         AAdd( aVal, Upper( AllTrim( c ) ) )
      ENDIF
   NEXT

   RETURN aVal

/* Tous les dossiers en etat S / Y / Z (pour ecarter ces dossiers de la mise en surveillance). NIL si illisible. */
STATIC FUNCTION DossiersExclus()

   LOCAL hRes := { => }, aVal := ValeursRetrait(), nPosCle, nPosEtat

   IF ! OuvreEtats()
      RETURN NIL
   ENDIF
   nPosCle  := ETATS->( FieldPos( Cfg( "RETRAIT", "CHAMP_CLE", "NUMERODOSS" ) ) )
   nPosEtat := ETATS->( FieldPos( Cfg( "RETRAIT", "CHAMP_ETAT", "ETAT" ) ) )
   IF nPosCle == 0 .OR. nPosEtat == 0
      ETATS->( dbCloseArea() )
      RETURN NIL
   ENDIF
   ETATS->( ordSetFocus( 0 ) )
   ETATS->( dbGoTop() )
   DO WHILE ! ETATS->( Eof() )
      IF AScan( aVal, {| v | v == Upper( AllTrim( ToS( ETATS->( FieldGet( nPosEtat ) ) ) ) ) } ) > 0
         hRes[ AllTrim( ToS( ETATS->( FieldGet( nPosCle ) ) ) ) ] := .T.
      ENDIF
      ETATS->( dbSkip() )
   ENDDO
   ETATS->( dbCloseArea() )

   RETURN hRes

/* Surveillances a retirer. Renvoie un tableau de hashes (dossier, societe, portefeuille, etat, maj...).
   Par reference : cDepart (position de reprise utilisee), cMaxLu (plus grand UPDATED_AT lu),
   nLus (fiches lues), nCand (dossiers en etat S/Y/Z parmi elles), cErr (erreur bloquante). */
STATIC FUNCTION CalculeRetraits( lTout, cDepart, cMaxLu, nLus, nCand, cErr )

   LOCAL aVal := ValeursRetrait(), cChMaj := Cfg( "RETRAIT", "CHAMP_MAJ", "UPDATED_AT" )
   LOCAL nPosCle, nPosEtat, nPosMaj, cTag := "", hCand := { => }, cMaj, cEtat, cCle
   LOCAL cFicSuivi := CheminTravail( Cfg( "GENERAL", "FICHIER_SUIVI", "CsSuivi.dbf" ) ), lOk := .T.
   LOCAL hActif := { => }, hParSoc := { => }, aRes := {}, k, h, cSoc, c
   LOCAL hExclus, hDeb, hCleDe := { => }, hParCle := { => }, hVu := { => }, aLignes

   cDepart := iif( lTout, "", ToS( hb_HGetDef( LitEtat( "RETRAIT" ), "DERNIERE_MAJ", "" ) ) )
   cMaxLu  := cDepart
   nLus    := 0
   nCand   := 0
   cErr    := ""

   IF Empty( Cfg( "RETRAIT", "FICHIER_ETATS", "" ) )
      cErr := "aucun fichier des etats ([RETRAIT] FICHIER_ETATS) pour le mode " + NomMode()
      RETURN {}
   ENDIF
   IF ! OuvreEtats()
      cErr := "fichier des etats introuvable ou illisible : " + CheminDonnees( Cfg( "RETRAIT", "FICHIER_ETATS", "" ) )
      RETURN {}
   ENDIF
   nPosCle  := ETATS->( FieldPos( Cfg( "RETRAIT", "CHAMP_CLE", "NUMERODOSS" ) ) )
   nPosEtat := ETATS->( FieldPos( Cfg( "RETRAIT", "CHAMP_ETAT", "ETAT" ) ) )
   nPosMaj  := ETATS->( FieldPos( cChMaj ) )
   IF nPosCle == 0 .OR. nPosEtat == 0
      ETATS->( dbCloseArea() )
      cErr := "champ " + iif( nPosCle == 0, Cfg( "RETRAIT", "CHAMP_CLE", "NUMERODOSS" ), Cfg( "RETRAIT", "CHAMP_ETAT", "ETAT" ) ) + ;
              " absent du fichier des etats"
      RETURN {}
   ENDIF

   /* 1) fiches modifiees depuis la derniere fois (tag sur UPDATED_AT s'il existe, sinon lecture du fichier) */
   SELECT ETATS
   IF nPosMaj > 0 .AND. ! Empty( cDepart )
      cTag := TagChamp( cChMaj, Cfg( "RETRAIT", "TAG_MAJ", "" ) )
   ENDIF
   IF ! Empty( cTag )
      ETATS->( ordSetFocus( cTag ) )
      ETATS->( dbSeek( cDepart, .T. ) )
   ELSE
      ETATS->( ordSetFocus( 0 ) )
      ETATS->( dbGoTop() )
   ENDIF
   DO WHILE ! ETATS->( Eof() )
      cMaj := iif( nPosMaj > 0, AllTrim( ToS( ETATS->( FieldGet( nPosMaj ) ) ) ), "" )
      IF Empty( cTag ) .AND. ! Empty( cDepart ) .AND. cMaj < cDepart
         ETATS->( dbSkip() )
         LOOP
      ENDIF
      nLus++
      IF Empty( cMaxLu ) .OR. cMaj > cMaxLu     /* ( "x" > "" ) est faux en Harbour (SET EXACT OFF) */
         cMaxLu := cMaj
      ENDIF
      cEtat := Upper( AllTrim( ToS( ETATS->( FieldGet( nPosEtat ) ) ) ) )
      IF AScan( aVal, {| v | v == cEtat } ) > 0
         hCand[ AllTrim( ToS( ETATS->( FieldGet( nPosCle ) ) ) ) ] := { cEtat, cMaj }
      ENDIF
      ETATS->( dbSkip() )
   ENDDO
   ETATS->( dbCloseArea() )
   nCand := Len( hCand )
   IF Empty( hCand ) .OR. ! hb_FileExists( cFicSuivi )
      RETURN {}
   ENDIF

   /* 2) surveillances en cours d'apres le suivi : derniere ligne AJOUTE / DEJA / RETIRE (mode REEL)
         par dossier + portefeuille + societe */
   BEGIN SEQUENCE WITH {| e | Break( e ) }
      dbUseArea( .T., "SIXCDX", cFicSuivi, "AVERIF", .T., .T., CdpDbf() )
   RECOVER
      lOk := .F.
   END SEQUENCE
   IF ! lOk
      cErr := "fichier de suivi illisible : " + cFicSuivi
      RETURN {}
   ENDIF
   AVERIF->( ordSetFocus( 0 ) )
   AVERIF->( dbGoTop() )
   DO WHILE ! AVERIF->( Eof() )
      c := AllTrim( AVERIF->STATUT )
      IF AllTrim( AVERIF->MODE ) == "REEL" .AND. ! Empty( AVERIF->CS_ID ) .AND. ;
         ( c == "AJOUTE" .OR. c == "DEJA" .OR. c == "RETIRE" )
         k := AllTrim( AVERIF->CA ) + "|" + AllTrim( AVERIF->PORTF_ID ) + "|" + AllTrim( AVERIF->CS_ID )
         IF c == "RETIRE"
            IF hb_HHasKey( hActif, k )
               hb_HDel( hActif, k )
            ENDIF
         ELSE
            hActif[ k ] := { "LIGNE" => k, "MODE" => "REEL", "SERIE" => AVERIF->SERIE, "SIREN_ORI" => AVERIF->SIREN_ORI, ;
                             "DEB_RECNO" => AVERIF->DEB_RECNO, "CA" => AllTrim( AVERIF->CA ), "CODERELA" => AllTrim( AVERIF->CODERELA ), ;
                             "NOM_DEB" => AllTrim( AVERIF->NOM_DEB ), "SIREN" => AllTrim( AVERIF->SIREN ), ;
                             "CS_ID" => AllTrim( AVERIF->CS_ID ), "CS_NOM" => AllTrim( AVERIF->CS_NOM ), ;
                             "CS_VILLE" => ChampSuivi( "CS_VILLE" ), "PORTF_NOM" => AllTrim( AVERIF->PORTF_NOM ), ;
                             "PORTF_ID" => AllTrim( AVERIF->PORTF_ID ), "SCORE" => ChampSuivi( "SCORE" ) }
         ENDIF
      ENDIF
      AVERIF->( dbSkip() )
   ENDDO
   AVERIF->( dbCloseArea() )

   IF Empty( hActif )
      RETURN {}
   ENDIF

   /* 3) une societe peut servir a plusieurs dossiers. La mise en surveillance regroupe sur une seule
         ligne du suivi les dossiers d'un meme groupe ayant le meme SIREN (dossiers en double) : le
         fichier des debiteurs donne, pour chaque groupe|SIREN, les dossiers encore actifs, et le
         groupe|SIREN des dossiers en etat S / Y / Z. Les etats complets sont relus : un dossier passe
         en S avant la derniere fois n'est plus dans hCand mais ne garde plus la societe. */
   hExclus := DossiersExclus()
   IF hExclus == NIL
      cErr := "fichier des etats illisible : " + CheminDonnees( Cfg( "RETRAIT", "FICHIER_ETATS", "" ) )
      RETURN {}
   ENDIF
   hDeb := DossiersDebiteurs( hExclus, hCand, @hCleDe, @cErr )
   IF ! Empty( cErr )
      RETURN {}
   ENDIF
   FOR EACH h IN hActif
      cSoc := h[ "PORTF_ID" ] + "|" + h[ "CS_ID" ]
      IF ! hb_HHasKey( hParSoc, cSoc )
         hParSoc[ cSoc ] := {}
      ENDIF
      AAdd( hParSoc[ cSoc ], h )
      k := CleSuivi( h )
      IF ! hb_HHasKey( hParCle, k )
         hParCle[ k ] := {}
      ENDIF
      AAdd( hParCle[ k ], h )
   NEXT

   /* surveillances concernees : celles du dossier lui-meme, ou de la ligne du suivi qui le regroupe
      avec d'autres dossiers (meme groupe, meme SIREN) quand ces dossiers sont tous exclus */
   FOR EACH k IN hb_HKeys( hCand )
      aLignes := {}
      FOR EACH h IN hActif
         IF h[ "CA" ] == k
            AAdd( aLignes, h )
         ENDIF
      NEXT
      IF Empty( aLignes ) .AND. hb_HHasKey( hCleDe, k )
         FOR EACH h IN hb_HGetDef( hParCle, hCleDe[ k ], {} )
            IF hb_HHasKey( hExclus, h[ "CA" ] )
               AAdd( aLignes, h )
            ENDIF
         NEXT
      ENDIF
      FOR EACH h IN aLignes
         IF ! hb_HHasKey( hVu, h[ "LIGNE" ] )
            hVu[ h[ "LIGNE" ] ] := .T.
            h[ "ETAT" ]  := hCand[ k ][ 1 ]
            h[ "MAJ" ]   := hCand[ k ][ 2 ]
            h[ "DOSSIER_ETAT" ] := k        /* dossier dont l'etat a declenche le retrait */
            AAdd( aRes, h )
         ENDIF
      NEXT
   NEXT

   FOR EACH h IN aRes
      cCle := h[ "CA" ]
      h[ "PARTAGE" ]    := ""
      h[ "COMPAGNONS" ] := {}     /* autres lignes du suivi (dossiers exclus) sur la meme societe : retirees avec elle */
      FOR EACH c IN hParSoc[ h[ "PORTF_ID" ] + "|" + h[ "CS_ID" ] ]
         IF ! c[ "CA" ] == cCle
            IF hb_HHasKey( hExclus, c[ "CA" ] )
               IF ! hb_HHasKey( hVu, c[ "LIGNE" ] )
                  AAdd( h[ "COMPAGNONS" ], c )
               ENDIF
            ELSEIF Empty( h[ "PARTAGE" ] )
               h[ "PARTAGE" ] := c[ "CA" ]
            ENDIF
         ENDIF
      NEXT
      IF Empty( h[ "PARTAGE" ] )
         FOR EACH c IN hb_HGetDef( hDeb, CleSuivi( h ), {} )
            IF ! c == cCle
               h[ "PARTAGE" ] := c
               EXIT
            ENDIF
         NEXT
      ENDIF
   NEXT
   ASort( aRes,,, {| x, y | x[ "CA" ] < y[ "CA" ] } )

   RETURN aRes

/* Cle groupe|SIREN d'une ligne du suivi (celle que la mise en surveillance utilise contre les doublons) */
STATIC FUNCTION CleSuivi( h )
   RETURN Upper( AllTrim( h[ "SERIE" ] ) ) + "|" + AllTrim( h[ "SIREN_ORI" ] )

/* Lecture du fichier des debiteurs. Renvoie un hash groupe|SIREN -> { dossiers encore actifs }
   (filtre respecte, etat hors S / Y / Z). hCleDe recoit le groupe|SIREN des dossiers de hCand. */
STATIC FUNCTION DossiersDebiteurs( hExclus, hCand, hCleDe, cErr )

   LOCAL cFicDeb   := CheminDonnees( Cfg( "GENERAL", "FICHIER_DEBITEURS", "DebSiren.dbf" ) )
   LOCAL cFiltre   := Cfg( "CHAMPS", "FILTRE", "" ), bFiltre, xFiltre
   LOCAL cSerieDef := Cfg( "PORTEFEUILLE", "SERIE_PAR_DEFAUT", "ZZ" ), nLongGroupe := LongGroupe()
   LOCAL cChGroupe := Cfg( "PORTEFEUILLE", "CHAMP_GROUPE", "" )
   LOCAL nPosSiren, nPosCA, nPosRela, nPosGroupe := 0, aPosNom, aPosCP, aPosVille
   LOCAL hRes := { => }, cCA, cRela, cSirenOri, cCle, lOk := .T., lExclu

   IF ! hb_FileExists( cFicDeb )
      RETURN hRes
   ENDIF
   BEGIN SEQUENCE WITH {| e | Break( e ) }
      dbUseArea( .T., "SIXCDX", cFicDeb, "DEB", .T., .T., CdpDbf() )
   RECOVER
      lOk := .F.
   END SEQUENCE
   IF ! lOk
      cErr := "fichier des debiteurs illisible : " + cFicDeb
      RETURN hRes
   ENDIF
   DEB->( ordSetFocus( 0 ) )
   nPosSiren := DEB->( FieldPos( Cfg( "CHAMPS", "SIREN", "SIREN" ) ) )
   nPosCA    := DEB->( FieldPos( Cfg( "CHAMPS", "CA", "CA" ) ) )
   nPosRela  := DEB->( FieldPos( Cfg( "CHAMPS", "CODERELA", "CODERELA" ) ) )
   IF ! Empty( cChGroupe )
      nPosGroupe := DEB->( FieldPos( cChGroupe ) )
   ENDIF
   aPosNom   := PosChampsMuet( StrTran( Cfg( "CHAMPS", "NOM", "NOM" ), "|", "+" ) )
   aPosCP    := PosChampsMuet( Cfg( "CHAMPS", "CP", "" ) )
   aPosVille := PosChampsMuet( Cfg( "CHAMPS", "VILLE", "" ) )
   IF ! Empty( cFiltre )
      BEGIN SEQUENCE WITH {| e | Break( e ) }
         bFiltre := hb_macroBlock( cFiltre )
      RECOVER
         bFiltre := NIL
      END SEQUENCE
   ENDIF
   SELECT DEB
   DEB->( dbGoTop() )
   DO WHILE ! DEB->( Eof() )
      cCA := iif( nPosCA > 0, AllTrim( ToS( DEB->( FieldGet( nPosCA ) ) ) ), "" )
      lExclu := hb_HHasKey( hExclus, cCA )
      IF ! lExclu .OR. hb_HHasKey( hCand, cCA )
         cRela     := iif( nPosRela > 0, AllTrim( ToS( DEB->( FieldGet( nPosRela ) ) ) ), "" )
         cSirenOri := iif( nPosSiren > 0, SirenTexte( DEB->( FieldGet( nPosSiren ) ) ), "" )
         IF Empty( cSirenOri )
            cSirenOri := CleNom( PremierChamp( aPosNom ), ValeurChamps( aPosCP ), ValeurChamps( aPosVille ) )
         ENDIF
         cCle := AllTrim( GroupeFiche( nPosGroupe, cCA, cRela, cSerieDef, nLongGroupe ) ) + "|" + cSirenOri
         IF hb_HHasKey( hCand, cCA )
            hCleDe[ cCA ] := cCle
         ENDIF
         IF ! lExclu
            xFiltre := .T.
            IF bFiltre != NIL
               BEGIN SEQUENCE WITH {| e | Break( e ) }
                  xFiltre := Eval( bFiltre )
               RECOVER
                  xFiltre := .T.        /* filtre illisible : on considere le dossier actif (prudence) */
               END SEQUENCE
            ENDIF
            IF ! HB_ISLOGICAL( xFiltre ) .OR. xFiltre
               IF ! hb_HHasKey( hRes, cCle )
                  hRes[ cCle ] := {}
               ENDIF
               AAdd( hRes[ cCle ], cCA )
            ENDIF
         ENDIF
      ENDIF
      DEB->( dbSkip() )
   ENDDO
   DEB->( dbCloseArea() )

   RETURN hRes

/* SURVEIL : ecrit la date du jour dans le champ [RETRAIT] CHAMP_DATE_SURVEIL (AUDIENCE) du dossier, dans
   le fichier des etats (SCDEB2). Le fichier est ouvert en partage (lecture / ecriture) a la premiere
   ecriture, et ferme a la fin de SURVEIL (FermeEtatsMaj). Renvoie un texte pour le journal. */
STATIC FUNCTION NoteDateSurveil( cCA, hStat, dDate, lSiVide )

   LOCAL cChamp := Cfg( "RETRAIT", "CHAMP_DATE_SURVEIL", "" ), cFic, nArea := Select(), nPos, nPosCle
   LOCAL nRec, xAncien, lOk := .T., lVerrou := .F., i, cRes

   hb_default( @dDate, Date() )
   hb_default( @lSiVide, .F. )
   IF Empty( cChamp ) .OR. Empty( Cfg( "RETRAIT", "FICHIER_ETATS", "" ) ) .OR. s_lSimul .OR. Empty( cCA ) .OR. Empty( dDate )
      RETURN ""
   ENDIF
   IF ! Empty( s_cEtatsKo ) .AND. lSiVide
      RETURN ""                    /* rattrapage : erreur deja signalee une fois */
   ENDIF
   IF ! Empty( s_cEtatsKo )
      RETURN "  [" + cChamp + " non mis a jour]"
   ENDIF
   IF s_hEtatsRec == NIL
      /* premiere ecriture : ouverture partagee et table dossier -> enregistrement */
      cFic := CheminDonnees( Cfg( "RETRAIT", "FICHIER_ETATS", "" ) )
      BEGIN SEQUENCE WITH {| e | Break( e ) }
         dbUseArea( .T., "SIXCDX", cFic, "ETATSMAJ", .T., .F., CdpDbf() )
      RECOVER
         lOk := .F.
      END SEQUENCE
      IF ! lOk
         s_cEtatsKo := "impossible d'ouvrir " + cFic + " en ecriture"
      ELSE
         nPos    := ETATSMAJ->( FieldPos( cChamp ) )
         nPosCle := ETATSMAJ->( FieldPos( Cfg( "RETRAIT", "CHAMP_CLE", "NUMERODOSS" ) ) )
         IF nPos == 0 .OR. nPosCle == 0
            s_cEtatsKo := "champ " + iif( nPos == 0, cChamp, Cfg( "RETRAIT", "CHAMP_CLE", "NUMERODOSS" ) ) + " absent de " + cFic
            ETATSMAJ->( dbCloseArea() )
         ELSE
            s_hEtatsRec := { => }
            ETATSMAJ->( ordSetFocus( 0 ) )
            ETATSMAJ->( dbGoTop() )
            DO WHILE ! ETATSMAJ->( Eof() )
               s_hEtatsRec[ AllTrim( ToS( ETATSMAJ->( FieldGet( nPosCle ) ) ) ) ] := ETATSMAJ->( RecNo() )
               ETATSMAJ->( dbSkip() )
            ENDDO
         ENDIF
      ENDIF
      dbSelectArea( nArea )
      IF ! Empty( s_cEtatsKo )
         CsLog( "ATTENTION : date de surveillance (" + cChamp + ") non enregistree : " + s_cEtatsKo )
         RETURN "  [" + cChamp + " non mis a jour]"
      ENDIF
   ENDIF

   nRec := hb_HGetDef( s_hEtatsRec, cCA, 0 )
   IF nRec == 0 .AND. lSiVide
      RETURN ""
   ENDIF
   IF nRec == 0
      Compte( hStat, cChamp + " ABSENT" )
      RETURN "  [dossier absent de " + hb_FNameNameExt( Cfg( "RETRAIT", "FICHIER_ETATS", "" ) ) + "]"
   ENDIF
   nPos    := ETATSMAJ->( FieldPos( cChamp ) )
   nPosCle := ETATSMAJ->( FieldPos( Cfg( "RETRAIT", "CHAMP_CLE", "NUMERODOSS" ) ) )
   ETATSMAJ->( dbGoto( nRec ) )
   IF lSiVide .AND. ! Empty( ETATSMAJ->( FieldGet( nPos ) ) )
      RETURN ""                    /* deja renseigne : rien a faire */
   ENDIF
   IF ! AllTrim( ToS( ETATSMAJ->( FieldGet( nPosCle ) ) ) ) == cCA
      Compte( hStat, cChamp + " ERREUR" )
      RETURN "  [" + cChamp + " non mis a jour : fiche deplacee]"
   ENDIF
   /* la fiche peut etre verrouillee un instant par Deparcom : quelques essais */
   FOR i := 1 TO 5
      IF ETATSMAJ->( dbRLock( nRec ) )
         lVerrou := .T.
         EXIT
      ENDIF
      hb_idleSleep( 0.5 )
   NEXT
   IF ! lVerrou
      Compte( hStat, cChamp + " ERREUR" )
      RETURN "  [" + cChamp + " non mis a jour : fiche verrouillee]"
   ENDIF
   xAncien := ETATSMAJ->( FieldGet( nPos ) )
   DO CASE
   CASE ValType( xAncien ) == "D"
      ETATSMAJ->( FieldPut( nPos, dDate ) )
   CASE ValType( xAncien ) == "C"
      ETATSMAJ->( FieldPut( nPos, DToC( dDate ) ) )
   OTHERWISE
      ETATSMAJ->( dbRUnlock( nRec ) )
      Compte( hStat, cChamp + " ERREUR" )
      RETURN "  [" + cChamp + " non mis a jour : type de champ " + ValType( xAncien ) + "]"
   ENDCASE
   ETATSMAJ->( dbCommit() )
   ETATSMAJ->( dbRUnlock( nRec ) )
   Compte( hStat, cChamp + " MAJ" )
   cRes := "  [" + cChamp + " = " + DToC( dDate ) + ;
           iif( Empty( xAncien ), "", ", avant " + iif( ValType( xAncien ) == "D", DToC( xAncien ), AllTrim( xAncien ) ) ) + "]"

   RETURN cRes

STATIC PROCEDURE FermeEtatsMaj()

   IF Select( "ETATSMAJ" ) > 0
      ETATSMAJ->( dbCommit() )
      ETATSMAJ->( dbCloseArea() )
   ENDIF
   s_hEtatsRec := NIL
   s_cEtatsKo  := ""

   RETURN

/* Fonction RETIRER (ligne de commande ou menu) */
STATIC PROCEDURE RetireSurveillances()

   LOCAL aR, cDepart := "", cMaxLu := "", nLus := 0, nCand := 0, cErr := "", h, nStatus, cResp
   LOCAL cMinEchec := "", hStat := { => }, lInterrompu := .F., k, nRetire := 0, hFait := { => }, c, cSoc

   aR := CalculeRetraits( s_lToutRelire, @cDepart, @cMaxLu, @nLus, @nCand, @cErr )
   IF ! Empty( cErr )
      CsLog( "ERREUR : " + cErr )
      RETURN
   ENDIF
   CsLog( "Retraits : " + iif( Empty( cDepart ), "lecture complete du fichier des etats", ;
                               "fiches modifiees depuis " + FormatMaj( cDepart ) ) + ;
          " - " + hb_ntos( nLus ) + " fiche(s) lue(s), " + hb_ntos( nCand ) + " dossier(s) en etat " + ;
          Cfg( "RETRAIT", "VALEURS", "S,Y,Z" ) + ", " + hb_ntos( Len( aR ) ) + " surveillance(s) concernee(s)" )

   IF ! Empty( aR ) .AND. ! s_lSimul .AND. ! Authentifier()
      RETURN                                   /* la position de reprise n'avance pas */
   ENDIF
   PrepareArret()
   FOR EACH h IN aR
      IF DemandeArret()
         lInterrompu := .T.
         /* les surveillances non traitees seront relues au prochain passage */
         FOR k := h:__enumIndex() TO Len( aR )
            cMinEchec := MinMaj( cMinEchec, aR[ k ][ "MAJ" ] )
         NEXT
         EXIT
      ENDIF
      DO CASE
      CASE ! Empty( h[ "PARTAGE" ] )
         CsLog( "CONSERVE  " + h[ "CA" ] + "  " + h[ "CS_NOM" ] + " (" + h[ "PORTF_NOM" ] + ") : societe aussi surveillee pour le dossier " + h[ "PARTAGE" ] )
         Compte( hStat, "CONSERVE" )
      CASE s_lSimul
         CsLog( "SIMULE    " + h[ "CA" ] + "  " + h[ "CS_NOM" ] + " (" + h[ "SIREN" ] + ") retiree de " + h[ "PORTF_NOM" ] + ;
                "  [etat " + h[ "ETAT" ] + EtatDe( h ) + "]" )
         Compte( hStat, "SIMULE" )
      OTHERWISE
         nStatus := 0
         cResp   := ""
         cSoc    := h[ "PORTF_ID" ] + "|" + h[ "CS_ID" ]
         IF hb_HHasKey( hFait, cSoc )
            nStatus := 204      /* societe deja retiree pour un autre dossier de cette liste */
         ELSE
            HttpJson( "DELETE", "/monitoring/portfolios/" + h[ "PORTF_ID" ] + "/companies/" + h[ "CS_ID" ], NIL, @nStatus, @cResp )
         ENDIF
         IF ( nStatus >= 200 .AND. nStatus < 300 ) .OR. nStatus == 404
            hFait[ cSoc ] := .T.
            NoteSuiviAV( h, "RETIRE", "Retiree (etat " + h[ "ETAT" ] + ", maj " + FormatMaj( h[ "MAJ" ] ) + ")" + ;
                                      iif( nStatus == 404, " - deja absente chez Creditsafe", "" ) )
            FOR EACH c IN h[ "COMPAGNONS" ]
               NoteSuiviAV( c, "RETIRE", "Retiree avec le dossier " + h[ "CA" ] + " (meme societe)" )
            NEXT
            CsLog( "RETIRE    " + h[ "CA" ] + "  " + h[ "CS_NOM" ] + " (" + h[ "SIREN" ] + ") retiree de " + h[ "PORTF_NOM" ] + ;
                   "  [etat " + h[ "ETAT" ] + EtatDe( h ) + "]" + iif( nStatus == 404, " (deja absente chez Creditsafe)", "" ), .T. )
            Compte( hStat, "RETIRE" )
            nRetire++
         ELSE
            CsLog( "ERREUR    " + h[ "CA" ] + "  " + h[ "CS_NOM" ] + " : HTTP " + hb_ntos( nStatus ) + " " + MessageErreur( cResp ) )
            Compte( hStat, "ERREUR" )
            cMinEchec := MinMaj( cMinEchec, h[ "MAJ" ] )
         ENDIF
      ENDCASE
   NEXT

   /* position de reprise : jusqu'a la plus ancienne surveillance non traitee, sinon jusqu'a la derniere fiche lue */
   IF ! s_lSimul .AND. ( ! Empty( cMaxLu ) .OR. ! Empty( cMinEchec ) )
      k := iif( Empty( cMinEchec ), cMaxLu, cMinEchec )
      EcritEtat( "RETRAIT", { "DERNIERE_MAJ" => k, "DATE" => DToC( Date() ) + " " + Left( Time(), 5 ) } )
      CsLog( "Prochaine reprise : fiches modifiees depuis " + FormatMaj( k ) + iif( lInterrompu, " (traitement interrompu)", "" ) )
   ENDIF
   CsLog( "Bilan :" )
   FOR EACH k IN hb_HKeys( hStat )
      CsLog( "   " + PadR( k, 12 ) + Str( hStat[ k ], 7 ) )
   NEXT
   HB_SYMBOL_UNUSED( nRetire )

   RETURN

/* " du dossier X" quand l'etat vient d'un autre dossier regroupe sur la meme ligne du suivi */
STATIC FUNCTION EtatDe( h )
   RETURN iif( h[ "DOSSIER_ETAT" ] == h[ "CA" ], "", " du dossier " + h[ "DOSSIER_ETAT" ] )

STATIC FUNCTION MinMaj( cA, cB )
   RETURN iif( Empty( cA ), cB, iif( Empty( cB ), cA, iif( cA < cB, cA, cB ) ) )

/* "20260326_154200" -> "26/03/2026 15:42:00" (sinon la valeur telle quelle) */
STATIC FUNCTION FormatMaj( c )

   c := AllTrim( ToS( c ) )
   IF Len( c ) == 15 .AND. SubStr( c, 9, 1 ) == "_"
      RETURN SubStr( c, 7, 2 ) + "/" + SubStr( c, 5, 2 ) + "/" + Left( c, 4 ) + " " + ;
             SubStr( c, 10, 2 ) + ":" + SubStr( c, 12, 2 ) + ":" + SubStr( c, 14, 2 )
   ENDIF

   RETURN c

/* Menu : liste des surveillances qui seraient retirees, puis retrait apres confirmation */
STATIC PROCEDURE ListeRetraits()

   LOCAL aListe, nPos := 1, oB, nTouche, aPos, lFin := .F., lRelire := .T., lFond := .T., lTout := .F.
   LOCAL cDepart, cMaxLu, nLus, nCand, cErr, cInfo := "", nARetirer, aBoutons

   DO WHILE ! lFin .AND. ! s_lFermer
      IF lRelire
         SetColor( COUL_FOND )
         CLS
         @ Int( MaxRow() / 2 ), 0 SAY PadC( "Lecture du fichier des etats...", MaxCol() + 1 )
         cDepart := ""
         cMaxLu  := ""
         nLus    := 0
         nCand   := 0
         cErr    := ""
         aListe  := CalculeRetraits( lTout, @cDepart, @cMaxLu, @nLus, @nCand, @cErr )
         nARetirer := 0
         AEval( aListe, {| h | iif( Empty( h[ "PARTAGE" ] ), nARetirer++, NIL ) } )
         cInfo := iif( ! Empty( cErr ), "ERREUR : " + cErr, ;
                  iif( Empty( cDepart ), "Lecture complete", "Fiches modifiees depuis " + FormatMaj( cDepart ) ) + ;
                  " : " + hb_ntos( nLus ) + " lue(s), " + hb_ntos( nCand ) + " dossier(s) en etat " + ;
                  Cfg( "RETRAIT", "VALEURS", "S,Y,Z" ) + iif( s_lSimul, "   [mode SIMULATION : rien ne sera supprime]", "" ) )
         nPos    := 1
         oB      := NavigateurRetraits( aListe, @nPos )
         lRelire := .F.
         lFond   := .T.
      ENDIF
      aBoutons := { "Retirer (" + hb_ntos( nARetirer ) + ")", iif( lTout, "Depuis la derniere fois", "Tout relire" ), ;
                    "Actualiser", "Retour au menu" }

      DispBegin()
      IF lFond
         SetColor( COUL_FOND )
         CLS
         @ 0, 0 SAY PadC( "SURVEILLANCES A RETIRER (" + hb_ntos( Len( aListe ) ) + ")  -  MODE " + Upper( NomMode() ), MaxCol() + 1 ) COLOR COUL_TITRE
         @ 1, 2 SAY Left( cInfo, MaxCol() - 3 ) COLOR iif( "ERREUR" $ cInfo, "GR+/B", COUL_FOND )
         DispBox( LV_HAUT - 1, 0, LV_BAS + 1, MaxCol(), B_DOUBLE_SINGLE + " ", "W+/B" )
         IF Empty( aListe )
            @ LV_HAUT + 2, 4 SAY "Aucune surveillance a retirer."
         ELSE
            @ LV_BAS + 2, 24 SAY "Gardee (en jaune) : la societe sert aussi au dossier indique, encore actif."
         ENDIF
         aPos := DessineBoutons( aBoutons, LIG_BOUTONS + 1 )
         IF oB != NIL
            oB:refreshAll()
         ENDIF
         lFond := .F.
      ENDIF
      IF oB != NIL
         oB:forceStable()
         oB:colorRect( { oB:rowPos, 1, oB:rowPos, oB:colCount }, { 2, 2 } )
         @ LV_BAS + 2, 2 SAY PadR( "Ligne " + hb_ntos( nPos ) + " / " + hb_ntos( Len( aListe ) ), 20 ) COLOR COUL_FOND
      ENDIF
      DispEnd()

      nTouche := Inkey( 0, iif( oB == NIL, INKEY_KEYBOARD + INKEY_LDOWN + HB_INKEY_GTEVENT, HB_INKEY_ALL ) )
      DO CASE
      CASE nTouche == HB_K_CLOSE
         s_lFermer := .T.
      CASE nTouche == K_ESC .OR. nTouche == K_RBUTTONDOWN
         lFin := .T.
      CASE nTouche == K_LBUTTONDOWN .OR. nTouche == K_LDBLCLK
         IF oB != NIL .AND. LigneSouris( oB, Len( aListe ), @nPos )
            /* ligne choisie */
         ELSE
            SWITCH BoutonClique( aBoutons, aPos, LIG_BOUTONS + 1 )
            CASE 1
               IF nARetirer == 0
                  Attente( "Aucune surveillance a retirer.", "OK" )
               ELSEIF s_lSimul .OR. Confirme( "Retirer " + hb_ntos( nARetirer ) + " societe(s) de la surveillance Creditsafe (" + ;
                                              Upper( Cfg( "API", "ENVIRONNEMENT", "SANDBOX" ) ) + ") ?" )
                  s_lToutRelire := lTout
                  LanceFonction( "RETIRER" )
                  s_lToutRelire := .F.
                  lTout   := .F.
                  lRelire := .T.
               ENDIF
               lFond := .T.
               EXIT
            CASE 2
               lTout   := ! lTout
               lRelire := .T.
               EXIT
            CASE 3
               lRelire := .T.
               EXIT
            CASE 4
               lFin := .T.
               EXIT
            ENDSWITCH
         ENDIF
      CASE nTouche == K_MOUSEMOVE
         IF oB != NIL
            LigneSouris( oB, Len( aListe ), @nPos )
         ENDIF
      CASE oB != NIL .AND. nTouche < 1000 .OR. nTouche == K_MWFORWARD .OR. nTouche == K_MWBACKWARD
         IF oB != NIL
            oB:refreshCurrent()
            oB:applyKey( nTouche )
         ENDIF
      ENDCASE
   ENDDO
   SetColor( COUL_MENU )

   RETURN

STATIC FUNCTION NavigateurRetraits( aListe, nPos )

   LOCAL oB, oC, aCols, aC, nLibre, bCoul

   IF Empty( aListe )
      RETURN NIL
   ENDIF
   oB := TBrowseNew( LV_HAUT, 1, LV_BAS, MaxCol() - 1 )
   oB:colorSpec     := COUL_LISTE
   oB:headSep       := Chr( 205 ) + Chr( 209 ) + Chr( 205 )
   oB:colSep        := " " + Chr( 179 ) + " "
   oB:autoLite      := .F.
   oB:goTopBlock    := {|| nPos := 1 }
   oB:goBottomBlock := {|| nPos := Len( aListe ) }
   oB:skipBlock     := {| n | n := Max( 1 - nPos, Min( Len( aListe ) - nPos, n ) ), nPos += n, n }
   /* conservees (societe partagee) en jaune */
   bCoul := {|| iif( Empty( aListe[ nPos ][ "PARTAGE" ] ), { 1, 2 }, { 3, 2 } ) }
   AEval( aListe, {| h | h[ "MAJ_AFF" ] := Left( FormatMaj( h[ "MAJ" ] ), 16 ), ;
                         h[ "ACTION" ]  := iif( Empty( h[ "PARTAGE" ] ), "A retirer", "Gardee (" + h[ "PARTAGE" ] + ")" ) } )

   IF MaxCol() >= 131
      aCols := { { LibCA(), "CA", LargeurCA( aListe ) }, { "Debiteur", "NOM_DEB", 18 }, { "Societe surveillee", "CS_NOM", 0 }, ;
                 { "SIREN", "SIREN", 9 }, { "Portefeuille", "PORTF_NOM", LargeurChamp( aListe, "PORTF_NOM", 12, 20 ) }, ;
                 { "Etat", "ETAT", 4 }, { "Mise a jour", "MAJ_AFF", 16 }, { "Action", "ACTION", LargeurChamp( aListe, "ACTION", 9, 20 ) } }
   ELSE
      aCols := { { LibCA(), "CA", LargeurCA( aListe ) }, { "Societe surveillee", "CS_NOM", 0 }, { "SIREN", "SIREN", 9 }, ;
                 { "Etat", "ETAT", 4 }, { "Action", "ACTION", LargeurChamp( aListe, "ACTION", 9, 20 ) } }
   ENDIF
   nLibre := ( oB:nRight - oB:nLeft + 1 ) - ( Len( aCols ) - 1 ) * 3
   AEval( aCols, {| a | nLibre -= a[ 3 ] } )
   FOR EACH aC IN aCols
      IF aC[ 3 ] == 0
         aC[ 3 ] := Max( 8, nLibre )
      ENDIF
      oC := TBColumnNew( aC[ 1 ], ColonneAV( aListe, @nPos, aC[ 2 ], aC[ 3 ] ) )
      oC:width      := aC[ 3 ]
      oC:colorBlock := bCoul
      oB:addColumn( oC )
   NEXT

   RETURN oB

/* ==========================================================================
 *  SOCIETES SOUS SURVEILLANCE
 *  Source : Creditsafe (societes de chaque portefeuille PREFIXE_NOM...), completees par le
 *  fichier de suivi (CA, debiteur, date d'ajout) grace a l'identifiant Creditsafe.
 *  Si Creditsafe est injoignable : societes AJOUTE / DEJA du suivi (mode REEL).
 * ========================================================================== */
STATIC PROCEDURE ListeSurveillance()

   LOCAL aListe, cSource := "", nPos := 1, oB, nTouche, aPos, lFin := .F., lRelire := .T., lFond := .T.
   LOCAL aBoutons := iif( MaxCol() >= 131, { "Actualiser", "Copier le SIREN", "Retour au menu" }, ;
                                           { "Actualiser", "Copier", "Menu" } )

   DO WHILE ! lFin .AND. ! s_lFermer
      IF lRelire
         SetColor( COUL_FOND )
         CLS
         @ Int( MaxRow() / 2 ), 0 SAY PadC( "Lecture des societes sous surveillance chez Creditsafe...", MaxCol() + 1 )
         aListe  := LitSurveillance( @cSource )
         nPos    := 1
         oB      := NavigateurSurveillance( aListe, @nPos )
         lRelire := .F.
         lFond   := .T.
      ENDIF

      DispBegin()
      IF lFond
         SetColor( COUL_FOND )
         CLS
         @ 0, 0 SAY PadC( "SOCIETES SOUS SURVEILLANCE (" + hb_ntos( Len( aListe ) ) + ")", MaxCol() + 1 ) COLOR COUL_TITRE
         @ 1, 2 SAY Left( "Source : " + cSource, MaxCol() - 3 ) COLOR iif( "ATTENTION" $ cSource, "GR+/B", COUL_FOND )
         DispBox( LV_HAUT - 1, 0, LV_BAS + 1, MaxCol(), B_DOUBLE_SINGLE + " ", "W+/B" )
         IF Empty( aListe )
            @ LV_HAUT + 2, 4 SAY "Aucune societe sous surveillance."
         ELSE
            @ LV_BAS + 2, 24 SAY "Molette, fleches, PgUp/PgDn : defiler."
         ENDIF
         aPos := DessineBoutons( aBoutons, LIG_BOUTONS + 1 )
         IF oB != NIL
            oB:refreshAll()
         ENDIF
         lFond := .F.
      ENDIF
      IF oB != NIL
         oB:forceStable()
         oB:colorRect( { oB:rowPos, 1, oB:rowPos, oB:colCount }, { 2, 2 } )
         @ LV_BAS + 2, 2 SAY PadR( "Ligne " + hb_ntos( nPos ) + " / " + hb_ntos( Len( aListe ) ), 20 ) COLOR COUL_FOND
      ENDIF
      DispEnd()

      nTouche := Inkey( 0, iif( oB == NIL, INKEY_KEYBOARD + INKEY_LDOWN + HB_INKEY_GTEVENT, HB_INKEY_ALL ) )
      DO CASE
      CASE nTouche == HB_K_CLOSE
         s_lFermer := .T.
      CASE nTouche == K_ESC .OR. nTouche == K_RBUTTONDOWN
         lFin := .T.
      CASE nTouche == K_LBUTTONDOWN .OR. nTouche == K_LDBLCLK
         IF oB != NIL .AND. LigneSouris( oB, Len( aListe ), @nPos )
            /* clic sur une ligne : elle devient la ligne choisie */
         ELSE
            SWITCH BoutonClique( aBoutons, aPos, LIG_BOUTONS + 1 )
            CASE 1
               lRelire := .T.
               EXIT
            CASE 2
               IF oB != NIL
                  CopieSiren( aListe[ nPos ] )
                  lFond := .T.
               ENDIF
               EXIT
            CASE 3
               lFin := .T.
               EXIT
            ENDSWITCH
         ENDIF
      CASE nTouche == K_MOUSEMOVE
         IF oB != NIL
            LigneSouris( oB, Len( aListe ), @nPos )
         ENDIF
      CASE oB != NIL .AND. nTouche < 1000 .OR. nTouche == K_MWFORWARD .OR. nTouche == K_MWBACKWARD
         IF oB != NIL
            oB:refreshCurrent()
            oB:applyKey( nTouche )
         ENDIF
      ENDCASE
   ENDDO
   SetColor( COUL_MENU )

   RETURN

/* Societes sous surveillance : tableau de hashes PORTF, CA, NOM_DEB, CS_NOM, SIREN, CS_VILLE, DATE, CS_ID.
   cSource (par reference) decrit l'origine de la liste. */
STATIC FUNCTION LitSurveillance( cSource )

   LOCAL cPrefixe := Upper( Cfg( "PORTEFEUILLE", "PREFIXE_NOM", "DEB-" ) )
   LOCAL hSuivi := SuiviSurveilles(), aListe := {}, hPort, cNom, aSoc, hC, h, cId, lOk := .T., nPort := 0

   IF Authentifier()
      hPort := ListePortefeuilles()
      FOR EACH cNom IN hb_HKeys( hPort )
         IF ! Empty( cPrefixe ) .AND. ! Left( cNom, Len( cPrefixe ) ) == cPrefixe
            LOOP
         ENDIF
         nPort++
         aSoc := SocietesPortefeuille( hPort[ cNom ], @lOk )
         FOR EACH hC IN aSoc
            cId := ToS( PremierNonVide( { JGet( hC, "id" ), JGet( hC, "companyId" ), JGet( hC, "connectId" ) } ) )
            h := iif( hb_HHasKey( hSuivi, cId ), hb_HClone( hSuivi[ cId ] ), ;
                      { "CA" => "", "NOM_DEB" => "", "SIREN" => "", "CS_VILLE" => "", "DATE" => "" } )
            h[ "PORTF" ]  := cNom
            h[ "CS_ID" ]  := cId
            h[ "CS_NOM" ] := PremierNonVide( { JGet( hC, "name" ), JGet( hC, "companyName" ), hb_HGetDef( h, "CS_NOM", "" ) } )
            IF Empty( h[ "CA" ] )
               h[ "CA" ] := ToS( JGet( hC, "personalReference" ) )         /* le CA est envoye en reference */
            ENDIF
            IF Empty( h[ "NOM_DEB" ] )
               h[ "NOM_DEB" ] := ToS( JGet( hC, "freeText" ) )             /* et le nom du debiteur en texte libre */
            ENDIF
            IF Empty( h[ "SIREN" ] )
               h[ "SIREN" ] := Left( Chiffres( ToS( PremierNonVide( { JGet( hC, "regNo" ), JGet( hC, "registrationNumber" ) } ) ) ), 9 )
            ENDIF
            AAdd( aListe, h )
         NEXT
      NEXT
      cSource := "Creditsafe (" + Upper( Cfg( "API", "ENVIRONNEMENT", "SANDBOX" ) ) + "), " + hb_ntos( nPort ) + ;
                 " portefeuille(s) " + Cfg( "PORTEFEUILLE", "PREFIXE_NOM", "DEB-" ) + "..., complete par le fichier de suivi" + ;
                 iif( lOk, "", "  -  ATTENTION : lecture incomplete d'un portefeuille (voir le journal)" )
   ELSE
      /* Creditsafe injoignable : ce que le suivi indique comme ajoute */
      FOR EACH h IN hSuivi
         AAdd( aListe, h )
      NEXT
      cSource := "fichier de suivi  -  ATTENTION : Creditsafe injoignable (voir le journal), liste a confirmer"
   ENDIF
   ASort( aListe,,, {| x, y | iif( x[ "PORTF" ] == y[ "PORTF" ], x[ "CA" ] < y[ "CA" ], x[ "PORTF" ] < y[ "PORTF" ] ) } )

   RETURN aListe

/* Societes d'un portefeuille Creditsafe (toutes les pages). lOk passe a .F. si une page n'a pas pu etre lue. */
STATIC FUNCTION SocietesPortefeuille( cId, lOk )

   LOCAL aRes := {}, nPage := 0, nSize := 100, nStatus, cResp, hJson, aP, hC, lPage1 := .F., hVu := { => }, nNew, cCle

   DO WHILE nPage < 1000
      nStatus := 0
      cResp   := ""
      hJson   := NIL
      IF ! HttpJson( "GET", "/monitoring/portfolios/" + cId + "/companies?page=" + hb_ntos( nPage ) + "&pageSize=" + hb_ntos( nSize ), ;
                     NIL, @nStatus, @cResp, @hJson )
         IF nStatus != 404
            CsLog( "ERREUR lecture des societes du portefeuille " + cId + " : HTTP " + hb_ntos( nStatus ) + " " + MessageErreur( cResp ), .F. )
            lOk := .F.
         ENDIF
         EXIT
      ENDIF
      aP := iif( HB_ISARRAY( hJson ), hJson, JFindTableau( hJson, "id" ) )
      IF Empty( aP )
         aP := JFindTableau( hJson, "companyId" )
      ENDIF
      IF Empty( aP )
         /* pagination a partir de 1 ? */
         IF nPage == 0 .AND. ! lPage1
            lPage1 := .T.
            nPage  := 1
            LOOP
         ENDIF
         EXIT
      ENDIF
      nNew := 0
      FOR EACH hC IN aP
         cCle := ToS( PremierNonVide( { JGet( hC, "id" ), JGet( hC, "companyId" ), JGet( hC, "safeNumber" ) } ) )
         IF HB_ISHASH( hC ) .AND. ! hb_HHasKey( hVu, cCle )
            hVu[ cCle ] := .T.
            AAdd( aRes, hC )
            nNew++
         ENDIF
      NEXT
      IF Len( aP ) < nSize .OR. nNew == 0
         EXIT
      ENDIF
      nPage++
   ENDDO

   RETURN aRes

/* Suivi : derniere ligne AJOUTE / DEJA (mode REEL) de chaque societe, indexee par l'identifiant Creditsafe */
STATIC FUNCTION SuiviSurveilles()

   LOCAL cFic := CheminTravail( Cfg( "GENERAL", "FICHIER_SUIVI", "CsSuivi.dbf" ) ), hRes := { => }, lOk := .T., cId

   IF ! hb_FileExists( cFic )
      RETURN hRes
   ENDIF
   BEGIN SEQUENCE WITH {| e | Break( e ) }
      dbUseArea( .T., "SIXCDX", cFic, "AVERIF", .T., .T., CdpDbf() )
   RECOVER
      lOk := .F.
   END SEQUENCE
   IF ! lOk
      RETURN hRes
   ENDIF
   AVERIF->( ordSetFocus( 0 ) )
   AVERIF->( dbGoTop() )
   DO WHILE ! AVERIF->( Eof() )
      cId := AllTrim( AVERIF->CS_ID )
      IF AllTrim( AVERIF->MODE ) == "REEL" .AND. ! Empty( cId ) .AND. AllTrim( AVERIF->STATUT ) == "RETIRE"
         /* retiree depuis : n'est plus sous surveillance */
         IF hb_HHasKey( hRes, cId )
            hb_HDel( hRes, cId )
         ENDIF
      ELSEIF AllTrim( AVERIF->MODE ) == "REEL" .AND. ! Empty( cId ) .AND. ;
         ( AllTrim( AVERIF->STATUT ) == "AJOUTE" .OR. AllTrim( AVERIF->STATUT ) == "DEJA" )
         hRes[ cId ] := { "PORTF" => ChampSuivi( "PORTF_NOM" ), "CA" => ChampSuivi( "CA" ), "NOM_DEB" => ChampSuivi( "NOM_DEB" ), ;
                          "CS_NOM" => ChampSuivi( "CS_NOM" ), "SIREN" => ChampSuivi( "SIREN" ), "CS_VILLE" => ChampSuivi( "CS_VILLE" ), ;
                          "DATE" => DToC( AVERIF->DATE_TRT ), "CS_ID" => cId }
      ENDIF
      AVERIF->( dbSkip() )
   ENDDO
   AVERIF->( dbCloseArea() )

   RETURN hRes

/* TBrowse des societes sous surveillance (NIL si la liste est vide) */
STATIC FUNCTION NavigateurSurveillance( aListe, nPos )

   LOCAL oB, oC, aCols, aC, nLibre

   IF Empty( aListe )
      RETURN NIL
   ENDIF
   oB := TBrowseNew( LV_HAUT, 1, LV_BAS, MaxCol() - 1 )
   oB:colorSpec     := COUL_LISTE
   oB:headSep       := Chr( 205 ) + Chr( 209 ) + Chr( 205 )
   oB:colSep        := " " + Chr( 179 ) + " "
   oB:autoLite      := .F.
   oB:goTopBlock    := {|| nPos := 1 }
   oB:goBottomBlock := {|| nPos := Len( aListe ) }
   oB:skipBlock     := {| n | n := Max( 1 - nPos, Min( Len( aListe ) - nPos, n ) ), nPos += n, n }

   /* largeurs exactes (0 = calculee pour remplir la largeur utile) */
   IF MaxCol() >= 131
      aCols := { { "Portefeuille", "PORTF", LargeurChamp( aListe, "PORTF", 12, 20 ) }, { LibCA(), "CA", LargeurCA( aListe ) }, { "Debiteur", "NOM_DEB", 22 }, ;
                 { "Societe surveillee", "CS_NOM", 0 }, { "SIREN", "SIREN", 9 }, { "Ville", "CS_VILLE", 14 }, { "Ajoutee le", "DATE", 10 } }
   ELSE
      aCols := { { "Portefeuille", "PORTF", LargeurChamp( aListe, "PORTF", 12, 20 ) }, { LibCA(), "CA", LargeurCA( aListe ) }, { "Debiteur", "NOM_DEB", 14 }, ;
                 { "Societe surveillee", "CS_NOM", 0 }, { "SIREN", "SIREN", 9 } }
   ENDIF
   nLibre := ( oB:nRight - oB:nLeft + 1 ) - ( Len( aCols ) - 1 ) * 3
   AEval( aCols, {| a | nLibre -= a[ 3 ] } )
   FOR EACH aC IN aCols
      IF aC[ 3 ] == 0
         aC[ 3 ] := Max( 8, nLibre )
      ENDIF
      oC := TBColumnNew( aC[ 1 ], ColonneAV( aListe, @nPos, aC[ 2 ], aC[ 3 ] ) )
      oC:width := aC[ 3 ]
      oB:addColumn( oC )
   NEXT

   RETURN oB

/* Lit le suivi : derniere ligne de chaque debiteur (par mode) dont le statut est A_VERIFIER */
STATIC FUNCTION LitAVerifier( cMsg )

   LOCAL cFic := CheminTravail( Cfg( "GENERAL", "FICHIER_SUIVI", "CsSuivi.dbf" ) )
   LOCAL hDernier := { => }, aListe := {}, lOk := .T., h, k

   cMsg := ""
   IF ! hb_FileExists( cFic )
      cMsg := "(fichier de suivi introuvable)"
      RETURN {}
   ENDIF
   BEGIN SEQUENCE WITH {| e | Break( e ) }
      dbUseArea( .T., "SIXCDX", cFic, "AVERIF", .T., .T., CdpDbf() )
   RECOVER
      lOk := .F.
   END SEQUENCE
   IF ! lOk
      cMsg := "(impossible d'ouvrir " + cFic + ")"
      RETURN {}
   ENDIF
   AVERIF->( ordSetFocus( 0 ) )
   AVERIF->( dbGoTop() )
   DO WHILE ! AVERIF->( Eof() )
      IF AllTrim( AVERIF->STATUT ) == "A_VERIFIER"
         h := { => }
         FOR EACH k IN { "MODE", "DATE_TRT", "SERIE", "SIREN_ORI", "DEB_RECNO", "CODERELA", ;
                         "CA", "NOM_DEB", "ADR_DEB", "CP_DEB", "VILLE_DEB", "SIREN", ;
                         "CS_NOM", "CS_ADRESSE", "CS_CP", "CS_VILLE", "CS_STATUT", "CS_TYPE", "CS_ID", ;
                         "SCORE", "NB_RESULT", "PORTF_NOM", "MESSAGE" }
            h[ k ] := ChampSuivi( k )
         NEXT
         hDernier[ AllTrim( AVERIF->MODE ) + "|" + AVERIF->SERIE + AVERIF->SIREN_ORI ] := h
      ELSE
         /* traite depuis (ajoute, introuvable...) : n'est plus a verifier */
         hb_HDel( hDernier, AllTrim( AVERIF->MODE ) + "|" + AVERIF->SERIE + AVERIF->SIREN_ORI )
      ENDIF
      AVERIF->( dbSkip() )
   ENDDO
   AVERIF->( dbCloseArea() )

   FOR EACH h IN hDernier
      AAdd( aListe, h )
   NEXT
   /* reel d'abord, puis par CA */
   ASort( aListe,,, {| x, y | iif( x[ "MODE" ] == y[ "MODE" ], x[ "CA" ] < y[ "CA" ], x[ "MODE" ] == "REEL" ) } )

   RETURN aListe

/* Valeur d'un champ du suivi (vide si le champ n'existe pas dans un ancien fichier) */
STATIC FUNCTION ChampSuivi( cChamp )

   LOCAL nPos := AVERIF->( FieldPos( cChamp ) ), x

   IF nPos == 0
      RETURN ""
   ENDIF
   x := AVERIF->( FieldGet( nPos ) )

   RETURN iif( HB_ISSTRING( x ), AllTrim( x ), x )

/* Detail des debiteurs a verifier, a partir de aListe[ nInd ], avec navigation precedent / suivant.
   Un debiteur traite (SIREN reporte ou proposition rejetee) est retire de aListe et le suivant s'affiche.
   nInd (par reference) : dernier debiteur consulte. Renvoie .T. si au moins une proposition a ete traitee
   (la liste doit etre relue). */
STATIC FUNCTION DetailAVerifier( aListe, nInd )

   LOCAL aBoutons := iif( MaxCol() >= 131, ;
                          { "< Precedent", "Suivant >", "Reporter le SIREN", "Rejeter", "Copier le SIREN", "Retour a la liste" }, ;
                          { "<", ">", "Reporter", "Rejeter", "Copier", "Liste" } )
   LOCAL aPos, nTouche, lFin := .F., h, cMsg, nP, lReporte := .F., nAction

   DO WHILE ! lFin .AND. ! s_lFermer .AND. ! Empty( aListe )
      nInd := Max( 1, Min( nInd, Len( aListe ) ) )
      h    := aListe[ nInd ]
      cMsg := h[ "MESSAGE" ]
      DispBegin()
      SetColor( COUL_FOND )
      CLS
      @ 0, 0 SAY PadC( "DEBITEUR A VERIFIER " + hb_ntos( nInd ) + " / " + hb_ntos( Len( aListe ) ) + ;
                       "  -  " + h[ "MODE" ] + ", traite le " + DToC( h[ "DATE_TRT" ] ), MaxCol() + 1 ) COLOR COUL_TITRE

      IF MaxCol() >= 131
         DetailLarge( h, cMsg )
      ELSE
         DispBox( 1, 0, 6, MaxCol(), B_SINGLE + " ", "W+/B" )
         @ 1, 2 SAY " Debiteur " COLOR "W+/B"
         @ 2, 3 SAY PadR( LibCA(), 9 ) + ": " + h[ "CA" ]
         @ 3, 3 SAY "Nom      : " + h[ "NOM_DEB" ] COLOR "W+/B"
         @ 4, 3 SAY "Adresse  : " + Left( h[ "ADR_DEB" ], 64 )
         @ 5, 3 SAY "           " + h[ "CP_DEB" ] + " " + h[ "VILLE_DEB" ]

         DispBox( 7, 0, 14, MaxCol(), B_SINGLE + " ", "W+/B" )
         @ 7, 2 SAY " Societe proposee par Creditsafe " COLOR "W+/B"
         @  8, 3 SAY "Nom      : " + h[ "CS_NOM" ] COLOR "W+/B"
         @  9, 3 SAY "SIREN    : "
         @  9, 14 SAY " " + h[ "SIREN" ] + " " COLOR COUL_TITRE
         @ 10, 3 SAY "Adresse  : " + Left( h[ "CS_ADRESSE" ], 64 )
         @ 11, 3 SAY "           " + h[ "CS_CP" ] + " " + h[ "CS_VILLE" ]
         @ 12, 3 SAY "Etat     : " + h[ "CS_STATUT" ] + iif( Empty( h[ "CS_TYPE" ] ), "", "  (" + h[ "CS_TYPE" ] + ")" )
         BarreConfiance( 13, 50, NoteAV( h ), 18, "B" )
         @ 13, 70 SAY LibelleConfiance( NoteAV( h ) ) COLOR CouleurConfiance( NoteAV( h ) ) + "/B"
         @ 13, 3 SAY "Note     : " + hb_ntos( NoteAV( h ) ) + " / 100" + ;
                     "    " + hb_ntos( iif( HB_ISNUMERIC( h[ "NB_RESULT" ] ), h[ "NB_RESULT" ], 0 ) ) + " societe(s) trouvee(s)"

         DispBox( 15, 0, 19, MaxCol(), B_SINGLE + " ", "W+/B" )
         @ 15, 2 SAY " Resultat de la recherche " COLOR "W+/B"
         /* le message contient la 2e societe apres "|" : une ligne par societe */
         nP := At( "|", cMsg )
         IF nP > 0
            @ 16, 3 SAY Left( AllTrim( Left( cMsg, nP - 1 ) ), 75 )
            @ 17, 3 SAY Left( AllTrim( SubStr( cMsg, nP + 1 ) ), 75 )
         ELSE
            @ 16, 3 SAY Left( cMsg, 75 )
            @ 17, 3 SAY SubStr( cMsg, 76, 75 )
         ENDIF

         @ 20, 2 SAY "Bonne societe : Reporter le SIREN.  Mauvaise societe : Rejeter."
         @ 21, 2 SAY "< et > (ou fleches, PgUp/PgDn) : debiteur precedent / suivant."
      ENDIF
      aPos := DessineBoutons( aBoutons, LIG_BOUTONS + 1 )
      DispEnd()

      nTouche := Inkey( 0, INKEY_KEYBOARD + INKEY_LDOWN + HB_INKEY_GTEVENT )
      nAction := 0
      DO CASE
      CASE nTouche == HB_K_CLOSE
         s_lFermer := .T.
      CASE nTouche == K_ESC .OR. nTouche == K_ENTER
         lFin := .T.
      CASE nTouche == K_LEFT .OR. nTouche == K_UP .OR. nTouche == K_PGUP
         nAction := 1
      CASE nTouche == K_RIGHT .OR. nTouche == K_DOWN .OR. nTouche == K_PGDN
         nAction := 2
      CASE nTouche == K_HOME
         nInd := 1
      CASE nTouche == K_END
         nInd := Len( aListe )
      CASE nTouche == K_LBUTTONDOWN .OR. nTouche == K_LDBLCLK
         nAction := BoutonClique( aBoutons, aPos, LIG_BOUTONS + 1 )
      ENDCASE

      SWITCH nAction
      CASE 1                         /* precedent */
         IF nInd > 1
            nInd--
         ENDIF
         EXIT
      CASE 2                         /* suivant */
         IF nInd < Len( aListe )
            nInd++
         ENDIF
         EXIT
      CASE 3                         /* reporter : le debiteur sort de la liste, on affiche le suivant */
         IF ReporteSiren( h )
            lReporte := .T.
            hb_ADel( aListe, nInd, .T. )
         ENDIF
         EXIT
      CASE 4                         /* rejeter : idem */
         IF RejetteProposition( h )
            lReporte := .T.
            hb_ADel( aListe, nInd, .T. )
         ENDIF
         EXIT
      CASE 5
         CopieSiren( h )
         EXIT
      CASE 6
         lFin := .T.
         EXIT
      ENDSWITCH
   ENDDO

   RETURN lReporte

/* Jauge de confiance du detail (cadre de 4 lignes a partir de nLig, toute la largeur) :
   note, niveau en clair, barre de 0 a 100 et repere du seuil de mise en surveillance automatique */
STATIC PROCEDURE JaugeConfiance( nLig, nScore )

   LOCAL nAuto := Val( Cfg( "RECHERCHE", "SCORE_AUTO", "80" ) )
   LOCAL nCol := 30, nLarg := MaxCol() - nCol - 6, nRepere, cRepere

   DispBox( nLig, 0, nLig + 4, MaxCol(), B_SINGLE + " ", "W+/B" )
   @ nLig, 2 SAY " Confiance dans la proposition " COLOR "W+/B"
   @ nLig + 1, 3 SAY "Note " + Str( nScore, 3 ) + " / 100"
   @ nLig + 2, 3 SAY PadC( LibelleConfiance( nScore ), 13 ) COLOR "N/" + StrTran( CouleurConfiance( nScore ), "+", "" )
   @ nLig + 2, 17 SAY "confiance"
   BarreConfiance( nLig + 1, nCol, nScore, nLarg, "B" )
   BarreConfiance( nLig + 2, nCol, nScore, nLarg, "B" )
   /* echelle et repere du seuil de mise en surveillance automatique */
   nRepere := nCol + Round( nAuto * nLarg / 100, 0 )
   cRepere := hb_ntos( nAuto ) + " = seuil de surveillance automatique"
   @ nLig + 3, nCol SAY "0"
   @ nLig + 3, nCol + nLarg - 3 SAY "100"
   @ nLig + 3, nRepere SAY "^" COLOR "W+/B"
   IF nRepere + 2 + Len( cRepere ) <= nCol + nLarg - 5
      @ nLig + 3, nRepere + 2 SAY cRepere
   ELSE
      @ nLig + 3, nRepere - 1 - Len( cRepere ) SAY cRepere
   ENDIF

   RETURN

/* Detail en 132 colonnes : debiteur et societe proposee cote a cote */
STATIC PROCEDURE DetailLarge( h, cMsg )

   LOCAL nMil := Int( ( MaxCol() + 1 ) / 2 ), nL := nMil - 4, nP

   DispBox( 1, 0, 8, nMil - 1, B_SINGLE + " ", "W+/B" )
   @ 1, 2 SAY " Debiteur " COLOR "W+/B"
   @ 2, 3 SAY PadR( LibCA(), 9 ) + ": " + h[ "CA" ]
   @ 3, 3 SAY "Nom      : " + Left( h[ "NOM_DEB" ], nL - 11 ) COLOR "W+/B"
   @ 4, 3 SAY "Adresse  : " + Left( h[ "ADR_DEB" ], nL - 11 )
   @ 5, 3 SAY "           " + h[ "CP_DEB" ] + " " + h[ "VILLE_DEB" ]

   DispBox( 1, nMil, 8, MaxCol(), B_SINGLE + " ", "W+/B" )
   @ 1, nMil + 2 SAY " Societe proposee par Creditsafe " COLOR "W+/B"
   @ 2, nMil + 3 SAY "Nom      : " + Left( h[ "CS_NOM" ], nL - 11 ) COLOR "W+/B"
   @ 3, nMil + 3 SAY "SIREN    : "
   @ 3, nMil + 14 SAY " " + h[ "SIREN" ] + " " COLOR COUL_TITRE
   @ 4, nMil + 3 SAY "Adresse  : " + Left( h[ "CS_ADRESSE" ], nL - 11 )
   @ 5, nMil + 3 SAY "           " + h[ "CS_CP" ] + " " + h[ "CS_VILLE" ]
   @ 6, nMil + 3 SAY "Etat     : " + h[ "CS_STATUT" ] + iif( Empty( h[ "CS_TYPE" ] ), "", "  (" + h[ "CS_TYPE" ] + ")" )
   @ 7, nMil + 3 SAY "Note     : " + hb_ntos( NoteAV( h ) ) + " / 100    " + ;
                     hb_ntos( iif( HB_ISNUMERIC( h[ "NB_RESULT" ] ), h[ "NB_RESULT" ], 0 ) ) + " societe(s) trouvee(s)"

   JaugeConfiance( 10, NoteAV( h ) )

   DispBox( 15, 0, 19, MaxCol(), B_SINGLE + " ", "W+/B" )
   @ 15, 2 SAY " Resultat de la recherche " COLOR "W+/B"
   nP := At( "|", cMsg )
   IF nP > 0
      @ 16, 3 SAY Left( AllTrim( Left( cMsg, nP - 1 ) ), MaxCol() - 5 )
      @ 17, 3 SAY Left( AllTrim( SubStr( cMsg, nP + 1 ) ), MaxCol() - 5 )
   ELSE
      @ 16, 3 SAY Left( cMsg, MaxCol() - 5 )
      @ 17, 3 SAY SubStr( cMsg, MaxCol() - 4, MaxCol() - 5 )
   ENDIF

   @ 21, 2 SAY "Bonne societe    : Reporter le SIREN (ecrit dans le fichier des debiteurs, surveillance au prochain passage)."
   @ 22, 2 SAY "Mauvaise societe : Rejeter (le debiteur ne sera plus recherche par son nom)."
   @ 23, 2 SAY "< Precedent / Suivant > (ou fleches, PgUp/PgDn) : debiteur precedent / suivant de la liste."

   RETURN

/* Reporte le SIREN propose dans le fichier des debiteurs (DebSiren.dbf), apres confirmation.
   - fiche retrouvee par DEB_RECNO (CA verifie), sinon par le CA ;
   - jamais d'ecrasement d'un SIREN deja renseigne ;
   - fiche verrouillee le temps de l'ecriture ;
   - trace : ligne REPORTE dans le suivi (le debiteur sort de la liste) et ligne dans le journal.
   Renvoie .T. si le SIREN a ete ecrit. */
STATIC FUNCTION ReporteSiren( h )

   LOCAL cFic   := CheminDonnees( Cfg( "GENERAL", "FICHIER_DEBITEURS", "DebSiren.dbf" ) )
   LOCAL cChS   := Cfg( "CHAMPS", "SIREN", "SIREN" ), cChCA := Cfg( "CHAMPS", "CA", "CA" )
   LOCAL cSiren := h[ "SIREN" ], nRec := iif( HB_ISNUMERIC( h[ "DEB_RECNO" ] ), h[ "DEB_RECNO" ], 0 )
   LOCAL lOuvert := .F., lOk := .F., nPosS, nPosCA, lTrouve := .F., xVal, cErreur := "", nAutre := 0, cTag

   IF Len( cSiren ) != 9
      Attente( "Pas de SIREN valide pour cette proposition.", "OK" )
      RETURN .F.
   ENDIF
   IF Empty( h[ "CA" ] )
      Attente( "Debiteur sans CA dans le suivi : impossible de retrouver sa fiche.", "OK" )
      RETURN .F.
   ENDIF
   IF ! Confirme( "Ecrire le SIREN " + cSiren + " (" + Left( h[ "CS_NOM" ], 30 ) + ") dans la fiche du debiteur " + ;
                  h[ "CA" ] + " " + Left( h[ "NOM_DEB" ], 30 ) + " ?" )
      RETURN .F.
   ENDIF

   BEGIN SEQUENCE WITH {| e | Break( e ) }
      /* ouverture partagee, en ecriture : l'index de production est mis a jour */
      dbUseArea( .T., "SIXCDX", cFic, "DEBMAJ", .T., .F., CdpDbf() )
      lOuvert := .T.
   RECOVER
      cErreur := "Impossible d'ouvrir " + cFic + " en ecriture."
   END SEQUENCE

   IF lOuvert
      nPosS  := DEBMAJ->( FieldPos( cChS ) )
      nPosCA := DEBMAJ->( FieldPos( cChCA ) )
      DEBMAJ->( ordSetFocus( 0 ) )
      IF nPosS == 0 .OR. nPosCA == 0
         cErreur := "Champ " + iif( nPosS == 0, cChS, cChCA ) + " absent de " + cFic + " (voir [CHAMPS])."
      ELSE
         /* 1) la fiche notee lors du traitement, si son CA correspond */
         IF nRec > 0 .AND. nRec <= DEBMAJ->( LastRec() )
            DEBMAJ->( dbGoto( nRec ) )
            lTrouve := ! DEBMAJ->( Deleted() ) .AND. AllTrim( ToS( DEBMAJ->( FieldGet( nPosCA ) ) ) ) == h[ "CA" ]
         ENDIF
         /* 2) sinon recherche par le CA (tag d'index du CA s'il existe) : premiere fiche de ce CA sans SIREN */
         IF ! lTrouve
            SELECT DEBMAJ
            cTag := TagChamp( cChCA, Cfg( "SELECTION", "TAG_CA", "" ) )
            IF Empty( cTag )
               DEBMAJ->( dbGoTop() )
            ELSE
               DEBMAJ->( ordSetFocus( cTag ) )
               DEBMAJ->( dbSeek( h[ "CA" ], .T. ) )
            ENDIF
            DO WHILE ! DEBMAJ->( Eof() ) .AND. ;
                     ( Empty( cTag ) .OR. Left( ToS( DEBMAJ->( FieldGet( nPosCA ) ) ), Len( h[ "CA" ] ) ) == h[ "CA" ] )
               IF AllTrim( ToS( DEBMAJ->( FieldGet( nPosCA ) ) ) ) == h[ "CA" ]
                  IF Empty( DEBMAJ->( FieldGet( nPosS ) ) )
                     lTrouve := .T.
                     EXIT
                  ENDIF
                  nAutre := DEBMAJ->( RecNo() )
               ENDIF
               DEBMAJ->( dbSkip() )
            ENDDO
            IF ! lTrouve .AND. nAutre > 0
               /* ce CA existe mais a deja un SIREN */
               DEBMAJ->( dbGoto( nAutre ) )
               lTrouve := .T.
            ENDIF
         ENDIF
         xVal := iif( lTrouve, DEBMAJ->( FieldGet( nPosS ) ), NIL )
         DO CASE
         CASE ! lTrouve
            cErreur := "Fiche du debiteur " + h[ "CA" ] + " introuvable dans " + cFic + "."
         CASE ! Empty( xVal )
            cErreur := "Le debiteur " + h[ "CA" ] + " a deja un SIREN (" + AllTrim( ToS( xVal ) ) + ") : rien n'est modifie."
         CASE ! DEBMAJ->( RLock() )
            cErreur := "Fiche du debiteur " + h[ "CA" ] + " utilisee par un autre programme : reessayez plus tard."
         OTHERWISE
            DEBMAJ->( FieldPut( nPosS, iif( HB_ISNUMERIC( xVal ), Val( cSiren ), cSiren ) ) )
            DEBMAJ->( dbCommit() )
            DEBMAJ->( dbUnlock() )
            lOk := .T.
         ENDCASE
      ENDIF
      DEBMAJ->( dbCloseArea() )
   ENDIF

   IF ! lOk
      Attente( cErreur, "OK" )
      RETURN .F.
   ENDIF

   CsLog( "SIREN " + cSiren + " (" + h[ "CS_NOM" ] + ") reporte dans " + cFic + " pour le debiteur " + ;
          h[ "CA" ] + " " + h[ "NOM_DEB" ], .F. )
   NoteSuiviAV( h, "REPORTE", "SIREN reporte dans le fichier des debiteurs le " + DToC( Date() ) + " a " + Left( Time(), 5 ) )
   Attente( "SIREN " + cSiren + " reporte pour le debiteur " + h[ "CA" ] + ". Il sera mis en surveillance au prochain passage.", "OK" )

   RETURN .T.

/* Rejette la proposition (mauvaise societe), apres confirmation : rien n'est ecrit dans les debiteurs,
   ligne REJETE dans le suivi (le debiteur sort de la liste et n'est plus recherche par son nom,
   tant que son nom ou son adresse ne change pas) et trace dans le journal. Renvoie .T. si rejetee. */
STATIC FUNCTION RejetteProposition( h )

   IF ! Confirme( "Rejeter la proposition " + Left( h[ "CS_NOM" ], 30 ) + " (" + h[ "SIREN" ] + ") pour le debiteur " + ;
                  h[ "CA" ] + " " + Left( h[ "NOM_DEB" ], 30 ) + " ?" )
      RETURN .F.
   ENDIF
   IF ! NoteSuiviAV( h, "REJETE", "Proposition rejetee le " + DToC( Date() ) + " a " + Left( Time(), 5 ) + " : " + ;
                                  h[ "CS_NOM" ] + " (" + h[ "SIREN" ] + ")" )
      Attente( "Impossible d'ecrire dans le fichier de suivi : rien n'est modifie.", "OK" )
      RETURN .F.
   ENDIF
   CsLog( "Proposition " + h[ "CS_NOM" ] + " (" + h[ "SIREN" ] + ") rejetee pour le debiteur " + ;
          h[ "CA" ] + " " + h[ "NOM_DEB" ], .F. )

   RETURN .T.

/* Ligne de suivi (REPORTE, REJETE) avec la meme cle et le meme mode que la ligne A_VERIFIER */
STATIC FUNCTION NoteSuiviAV( h, cStatut, cMessage )

   LOCAL cFic := CheminTravail( Cfg( "GENERAL", "FICHIER_SUIVI", "CsSuivi.dbf" ) ), k, nPos

   IF ! OuvreSuivi( cFic )
      RETURN .F.
   ENDIF
   SUIVI->( dbAppend() )
   SUIVI->DATE_TRT := Date()
   SUIVI->HEURE    := Time()
   FOR EACH k IN { "MODE", "SERIE", "SIREN_ORI", "DEB_RECNO", "CA", "CODERELA", "NOM_DEB", "ADR_DEB", "CP_DEB", "VILLE_DEB", ;
                   "SIREN", "CS_ID", "CS_NOM", "CS_ADRESSE", "CS_CP", "CS_VILLE", "CS_STATUT", "CS_TYPE", "SCORE", "PORTF_NOM", "PORTF_ID" }
      nPos := SUIVI->( FieldPos( k ) )
      IF nPos > 0 .AND. hb_HHasKey( h, k ) .AND. ValType( h[ k ] ) == ValType( SUIVI->( FieldGet( nPos ) ) )
         SUIVI->( FieldPut( nPos, h[ k ] ) )
      ENDIF
   NEXT
   SUIVI->METHODE := iif( cStatut == "RETIRE", "", "NOM" )
   SUIVI->STATUT  := cStatut
   SUIVI->MESSAGE := cMessage
   SUIVI->( dbCommit() )
   SUIVI->( dbUnlock() )
   SUIVI->( dbCloseArea() )

   RETURN .T.

/* Copie le SIREN propose dans le presse-papiers */
STATIC PROCEDURE CopieSiren( h )

   IF Empty( h[ "SIREN" ] )
      Attente( "Pas de SIREN pour cette proposition.", "OK" )
   ELSE
      hb_gtInfo( HB_GTI_CLIPBOARDDATA, h[ "SIREN" ] )
      Attente( "SIREN " + h[ "SIREN" ] + " copie dans le presse-papiers (Ctrl+V pour le coller).", "OK" )
   ENDIF

   RETURN

/* Situation des debiteurs d'apres le fichier de suivi : dernier statut de chaque debiteur, par mode */
STATIC PROCEDURE BilanSuivi()

   LOCAL cFic := CheminTravail( Cfg( "GENERAL", "FICHIER_SUIVI", "CsSuivi.dbf" ) )
   LOCAL hDernier := { => }, hNb := { => }, aStatuts := {}, cCle, cStatut, nLigne, lOk := .T.
   LOCAL nPosMeth, nNom := 0, c

   SetColor( "W/N" )
   CLS
   IF ! hb_FileExists( cFic )
      QOut( "Fichier de suivi introuvable : " + cFic )
   ELSE
      BEGIN SEQUENCE WITH {| e | Break( e ) }
         dbUseArea( .T., "SIXCDX", cFic, "BILAN", .T., .T., CdpDbf() )
      RECOVER
         lOk := .F.
      END SEQUENCE
      IF ! lOk
         QOut( "Impossible d'ouvrir " + cFic )
      ELSE
         BILAN->( ordSetFocus( 0 ) )
         nPosMeth := BILAN->( FieldPos( "METHODE" ) )
         /* les lignes s'ajoutent a chaque passage : on garde la derniere de chaque debiteur */
         BILAN->( dbGoTop() )
         DO WHILE ! BILAN->( Eof() )
            cCle := AllTrim( BILAN->MODE ) + "|" + BILAN->SERIE + BILAN->SIREN_ORI
            hDernier[ cCle ] := { AllTrim( BILAN->MODE ), AllTrim( BILAN->STATUT ), ;
                                  iif( nPosMeth > 0, AllTrim( BILAN->( FieldGet( nPosMeth ) ) ), "" ) }
            BILAN->( dbSkip() )
         ENDDO
         BILAN->( dbCloseArea() )

         FOR EACH c IN hDernier
            cStatut := c[ 2 ]
            IF AScan( aStatuts, {| x | x == cStatut } ) == 0
               AAdd( aStatuts, cStatut )
            ENDIF
            hNb[ c[ 1 ] + "|" + cStatut ] := hb_HGetDef( hNb, c[ 1 ] + "|" + cStatut, 0 ) + 1
            IF c[ 1 ] == "REEL" .AND. c[ 3 ] == "NOM"
               nNom++
            ENDIF
         NEXT
         ASort( aStatuts )

         QOut( "Bilan du suivi : " + cFic )
         QOut( "(dernier traitement de chaque debiteur)" )
         QOut( "" )
         QOut( PadR( "Statut", 16 ) + PadL( "REEL", 10 ) + PadL( "SIMULATION", 12 ) )
         QOut( Replicate( "-", 38 ) )
         FOR EACH cStatut IN aStatuts
            QOut( PadR( cStatut, 16 ) + Str( hb_HGetDef( hNb, "REEL|" + cStatut, 0 ), 10 ) + ;
                  Str( hb_HGetDef( hNb, "SIMUL|" + cStatut, 0 ), 12 ) )
         NEXT
         IF Empty( aStatuts )
            QOut( "(aucun debiteur traite)" )
         ENDIF
         QOut( "" )
         QOut( "Dont " + hb_ntos( nNom ) + " debiteur(s) traite(s) en REEL par nom + adresse." )
         nLigne := AScan( aStatuts, {| x | x == "A_VERIFIER" } )
         IF nLigne > 0
            QOut( "A_VERIFIER : voir le choix 6 du menu (Reporter le SIREN ou Rejeter)." )
         ENDIF
      ENDIF
   ENDIF
   Attente( "", "Retour au menu" )
   SetColor( COUL_MENU )

   RETURN

/* ==========================================================================
 *  1) MISE EN SURVEILLANCE
 * ========================================================================== */

STATIC PROCEDURE MiseEnSurveillance()

   LOCAL cFicDeb   := CheminDonnees( Cfg( "GENERAL", "FICHIER_DEBITEURS", "DebSiren.dbf" ) )
   LOCAL cFicSuivi := CheminTravail( Cfg( "GENERAL", "FICHIER_SUIVI", "CsSuivi.dbf" ) )
   LOCAL cChSiren  := Cfg( "CHAMPS", "SIREN", "SIREN" )
   LOCAL cChCA     := Cfg( "CHAMPS", "CA", "CA" )
   LOCAL cChRela   := Cfg( "CHAMPS", "CODERELA", "CODERELA" )
   LOCAL cChNom    := Cfg( "CHAMPS", "NOM", "NOM" )
   LOCAL cChLimite := Cfg( "CHAMPS", "LIMITE", "" )
   LOCAL nPosLim   := 0
   LOCAL cFiltre   := Cfg( "CHAMPS", "FILTRE", "" )
   LOCAL lLuhn     := Cfg( "CHAMPS", "CONTROLE_LUHN", "1" ) == "1"
   LOCAL nMax      := Val( Cfg( "GENERAL", "MAX_DEBITEURS", "0" ) )
   LOCAL nPause    := Val( Cfg( "API", "PAUSE_MS", "250" ) ) / 1000
   LOCAL cPrefixe  := Cfg( "PORTEFEUILLE", "PREFIXE_NOM", "DEB-" )
   LOCAL cSerieDef := Cfg( "PORTEFEUILLE", "SERIE_PAR_DEFAUT", "ZZ" )
   LOCAL bFiltre, hVu := { => }, hPort, hStat := { => }
   LOCAL lParNom   := Cfg( "RECHERCHE", "PAR_NOM", "0" ) == "1"
   LOCAL lNomSeul  := Cfg( "RECHERCHE", "NOM_SEUL", "0" ) == "1"
   LOCAL aPosAdr, aPosCP, aPosVille
   LOCAL nPosSiren, nPosCA, nPosRela, aPosNom
   LOCAL cCA, cRela, cNom, xSiren, cSirenOri, cSiren, cSerie, cCle, cPortNom, cPortId
   LOCAL cAdr, cCP, cVille, lNom, lTrouve
   LOCAL hRes, nTraites := 0, k, xFiltre
   LOCAL aSeries, lValides := .T., cTag := "", lIndex := .F., nSerie := 1
   LOCAL cChGroupe := Cfg( "PORTEFEUILLE", "CHAMP_GROUPE", "" ), nPosGroupe := 0, nLongGroupe := LongGroupe()
   LOCAL cChSerie := ChampSerie(), nPosSerie
   /* fiches lues et ecartees (avec le motif), au total et pour la serie en cours */
   LOCAL hCpt := { => }, hCptSerie := { => }
   LOCAL hExclus := NIL, cDateSurv, cStatCle, cCALigne, dLigne

   IF ! hb_FileExists( cFicDeb )
      CsLog( "ERREUR : fichier debiteurs introuvable : " + cFicDeb )
      RETURN
   ENDIF
   IF ! OuvreSuivi( cFicSuivi )
      RETURN
   ENDIF

   BEGIN SEQUENCE WITH {| e | Break( e ) }
      /* ouverture partagee, lecture seule, codepage des DBF ; index CDX de production ouvert si present */
      dbUseArea( .T., "SIXCDX", cFicDeb, "DEB", .T., .T., CdpDbf() )
      DEB->( ordSetFocus( 0 ) )     /* lecture dans l'ordre physique */
   RECOVER
      CsLog( "ERREUR : impossible d'ouvrir " + cFicDeb )
      SUIVI->( dbCloseArea() )
      RETURN
   END SEQUENCE

   nPosSiren := DEB->( FieldPos( cChSiren ) )
   nPosCA    := DEB->( FieldPos( cChCA ) )
   nPosRela  := DEB->( FieldPos( cChRela ) )
   /* NOM=RS|NOM : premier champ non vide (raison sociale, sinon nom) */
   aPosNom   := PosChamps( StrTran( cChNom, "|", "+" ), cFicDeb )
   IF ! Empty( cChLimite )
      nPosLim := DEB->( FieldPos( cChLimite ) )
   ENDIF
   IF nPosSiren == 0
      IF ! lParNom
         CsLog( "ERREUR : champ " + cChSiren + " absent de " + cFicDeb + " (voir [CHAMPS] SIREN=)" )
         DEB->( dbCloseArea() )
         SUIVI->( dbCloseArea() )
         RETURN
      ENDIF
      CsLog( "ATTENTION : champ " + cChSiren + " absent de " + cFicDeb + " : recherche par nom et adresse uniquement" )
   ENDIF
   /* champs d'adresse pour la recherche par nom (plusieurs champs possibles : ADR1+ADR2) */
   aPosAdr   := PosChamps( Cfg( "CHAMPS", "ADRESSE", "" ), cFicDeb )
   aPosCP    := PosChamps( Cfg( "CHAMPS", "CP", "" ), cFicDeb )
   aPosVille := PosChamps( Cfg( "CHAMPS", "VILLE", "" ), cFicDeb )
   IF lParNom
      CsLog( "Recherche par nom et adresse active pour les debiteurs sans SIREN" + ;
             iif( Empty( aPosCP ) .AND. Empty( aPosVille ) .AND. ! lNomSeul, ;
                  " - ATTENTION : aucun champ CP ni VILLE, aucune recherche ne sera faite", "" ) )
   ENDIF
   IF ! Empty( cChGroupe )
      nPosGroupe := DEB->( FieldPos( cChGroupe ) )
      IF nPosGroupe == 0
         CsLog( "ATTENTION : champ " + cChGroupe + " ([PORTEFEUILLE] CHAMP_GROUPE) absent de " + cFicDeb + " : groupe par CA / CODERELA" )
      ENDIF
   ENDIF
   IF nPosGroupe == 0 .AND. nPosCA == 0 .AND. nPosRela == 0
      CsLog( "ATTENTION : ni " + cChCA + " ni " + cChRela + " presents : serie par defaut " + cSerieDef )
   ENDIF
   nPosSerie := DEB->( FieldPos( cChSerie ) )
   IF ! Empty( cFiltre )
      bFiltre := hb_macroBlock( cFiltre )
      CsLog( "Filtre debiteurs : " + cFiltre )
   ENDIF

   /* series a traiter ([SELECTION] SERIES ou 2e argument) : lecture par le tag d'index du CA */
   aSeries := ListeSeries( Cfg( "SELECTION", "SERIES", "" ), @lValides )
   IF ! lValides
      CsLog( "ERREUR : series invalides : " + Cfg( "SELECTION", "SERIES", "" ) + ;
             " (" + hb_ntos( LongSerie() ) + " lettres ou chiffres par serie, separees par des virgules)" )
      DEB->( dbCloseArea() )
      SUIVI->( dbCloseArea() )
      RETURN
   ENDIF
   IF Empty( aSeries )
      CsLog( "Series : toutes (tout le fichier des debiteurs)" )
   ELSEIF nPosSerie == 0
      CsLog( "ERREUR : champ " + cChSerie + " absent de " + cFicDeb + " : selection par series impossible" )
      DEB->( dbCloseArea() )
      SUIVI->( dbCloseArea() )
      RETURN
   ELSE
      cTag   := TagChamp( cChSerie, TagSerieCfg() )
      lIndex := ! Empty( cTag )
      CsLog( "Series (" + cChSerie + ") : " + ChaineSeries( aSeries ) + ;
             iif( lIndex, "  (lecture par le tag " + cTag + " : " + DEB->( ordKey( cTag ) ) + ")", ;
                  "  - ATTENTION : " + iif( Empty( TagSerieCfg() ), "pas de tag d'index sur " + cChSerie, ;
                       "tag " + TagSerieCfg() + " introuvable (ou sa cle n'est pas " + cChSerie + ")" ) + ;
                  ", lecture de tout le fichier" ) )
   ENDIF

   /* dossiers a ne pas surveiller : etat S / Y / Z dans le fichier des etats ([RETRAIT]) */
   IF Cfg( "RETRAIT", "EXCLURE_SURVEIL", "1" ) == "1" .AND. ! Empty( Cfg( "RETRAIT", "FICHIER_ETATS", "" ) )
      hExclus := DossiersExclus()
      IF hExclus == NIL
         CsLog( "ERREUR : fichier des etats illisible : " + CheminDonnees( Cfg( "RETRAIT", "FICHIER_ETATS", "" ) ) + ;
                " - mise en surveillance arretee" )
         DEB->( dbCloseArea() )
         SUIVI->( dbCloseArea() )
         RETURN
      ENDIF
      CsLog( "Dossiers exclus (etat " + Cfg( "RETRAIT", "VALEURS", "S,Y,Z" ) + " dans " + ;
             hb_FNameNameExt( Cfg( "RETRAIT", "FICHIER_ETATS", "" ) ) + ") : " + hb_ntos( Len( hExclus ) ) )
      SELECT DEB
   ENDIF

   /* en simulation on interroge quand meme l'API (lecture seule) mais on ne cree rien */
   IF ! Authentifier()
      DEB->( dbCloseArea() )
      SUIVI->( dbCloseArea() )
      RETURN
   ENDIF
   hPort := ListePortefeuilles()

   SELECT DEB
   IF lIndex
      DEB->( ordSetFocus( cTag ) )
      DEB->( dbSeek( aSeries[ 1 ], .T. ) )
      DebutSerie( aSeries[ 1 ], nPosSerie )
   ELSE
      DEB->( dbGoTop() )
   ENDIF
   PrepareArret()
   DO WHILE .T.

      /* selection par series */
      IF lIndex
         /* fin de la serie courante : on passe a la suivante (dbSeek sur le tag du CA) */
         DO WHILE nSerie <= Len( aSeries ) .AND. ;
                  ( DEB->( Eof() ) .OR. ! Left( DEB->( FieldGet( nPosSerie ) ), Len( aSeries[ nSerie ] ) ) == aSeries[ nSerie ] )
            FinSerie( aSeries[ nSerie ], hCptSerie )
            hCptSerie := { => }
            IF ++nSerie <= Len( aSeries )
               DEB->( dbSeek( aSeries[ nSerie ], .T. ) )
               DebutSerie( aSeries[ nSerie ], nPosSerie )
            ENDIF
         ENDDO
         IF nSerie > Len( aSeries )
            EXIT
         ENDIF
      ELSEIF DEB->( Eof() )
         EXIT
      ELSEIF ! Empty( aSeries ) .AND. ;
             AScan( aSeries, {| c | c == Left( DEB->( FieldGet( nPosSerie ) ), Len( c ) ) } ) == 0
         /* pas de tag : lecture de tout le fichier, on ne garde que les series demandees */
         DEB->( dbSkip() )
         LOOP
      ENDIF

      /* Echap ou fichier d'arret : on s'arrete proprement entre deux debiteurs */
      IF DemandeArret()
         EXIT
      ENDIF
      Ecart( hCpt, hCptSerie, "LUES" )

      IF bFiltre != NIL
         /* LOOP / EXIT interdits dans un BEGIN SEQUENCE : on passe par une variable */
         xFiltre := NIL
         BEGIN SEQUENCE WITH {| e | Break( e ) }
            xFiltre := Eval( bFiltre )
         RECOVER
            xFiltre := NIL
         END SEQUENCE
         IF ! HB_ISLOGICAL( xFiltre )
            CsLog( "ERREUR : expression FILTRE invalide : " + cFiltre )
            EXIT
         ENDIF
         IF ! xFiltre
            Ecart( hCpt, hCptSerie, "FILTRE" )
            DEB->( dbSkip() )
            LOOP
         ENDIF
      ENDIF

      cCA   := iif( nPosCA   > 0, AllTrim( ToS( DEB->( FieldGet( nPosCA ) ) ) ), "" )
      IF hExclus != NIL .AND. hb_HHasKey( hExclus, cCA )
         /* dossier en etat S / Y / Z : surveillance inutile */
         Ecart( hCpt, hCptSerie, "ETAT_EXCLU" )
         DEB->( dbSkip() )
         LOOP
      ENDIF
      cRela := iif( nPosRela > 0, AllTrim( ToS( DEB->( FieldGet( nPosRela ) ) ) ), "" )
      cNom  := PremierChamp( aPosNom )
      xSiren := DEB->( FieldGet( nPosSiren ) )

      /* Groupe (portefeuille) : [PORTEFEUILLE] CHAMP_GROUPE (en mode SC : champ DATE -> un portefeuille
         par mois, AAAA-MM), sinon 2 premieres lettres de CA, sinon de CODERELA */
      cSerie    := GroupeFiche( nPosGroupe, cCA, cRela, cSerieDef, nLongGroupe )
      cSirenOri := iif( nPosSiren > 0, SirenTexte( xSiren ), "" )
      cSiren := NormaliseSiren( cSirenOri )
      cAdr   := ValeurChamps( aPosAdr )
      cCP    := ValeurChamps( aPosCP )
      cVille := ValeurChamps( aPosVille )
      lNom   := .F.

      IF Empty( cSirenOri )
         /* pas de SIREN : recherche par nom + adresse si activee, sinon debiteur ecarte (compte dans le bilan) */
         IF ! lParNom .OR. Empty( cNom ) .OR. ;
            ( ! lNomSeul .AND. Empty( Chiffres( cCP ) ) .AND. Empty( cVille ) )
            Ecart( hCpt, hCptSerie, iif( ! lParNom, "SANS_SIREN_PAR_NOM_INACTIF", ;
                                         iif( Empty( cNom ), "SANS_SIREN_SANS_NOM", "SANS_SIREN_SANS_CP_VILLE" ) ) )
            DEB->( dbSkip() )
            LOOP
         ENDIF
         lNom   := .T.
         cSiren := ""
         /* cle de rapprochement stable : nom + CP + ville (une correction d'adresse relance la recherche) */
         cSirenOri := CleNom( cNom, cCP, cVille )
      ENDIF
      cCle := cSerie + "|" + cSirenOri

      cStatCle := ""
      cCALigne := ""
      dLigne   := CToD( "" )
      IF hb_HHasKey( hVu, cCle ) .OR. DejaTraite( cSerie, cSirenOri, lNom, @cStatCle, @cCALigne, @dLigne )
         Ecart( hCpt, hCptSerie, "DEJA_TRAITE" )
         /* dossier deja sous surveillance (lui-meme ou en double d'un autre dossier) : date de surveillance */
         IF hb_HHasKey( hVu, cCle )
            /* doublon d'un dossier traite dans ce passage : date du jour, comme ce dossier */
            IF hVu[ cCle ] == "AJOUTE" .OR. hVu[ cCle ] == "DEJA"
               cDateSurv := NoteDateSurveil( cCA, hStat )
               IF ! Empty( cDateSurv )
                  CsLog( PadR( cSerie, Max( 3, Len( cSerie ) + 1 ) ) + PadR( cSiren, 9 ) + iif( lNom, "* ", "  " ) + "DOUBLE     " + ;
                         cCA + " (meme societe que le dossier traite juste avant)" + cDateSurv )
               ENDIF
            ENDIF
         ELSEIF cStatCle == "AJOUTE" .OR. cStatCle == "DEJA"
            /* deja surveille lors d'un passage precedent : seulement si le champ est vide (rattrapage) ;
               le dossier de la ligne du suivi recoit la date de cette ligne, un doublon la date du jour */
            cDateSurv := NoteDateSurveil( cCA, hStat, iif( cCA == cCALigne, dLigne, Date() ), .T. )
            IF ! Empty( cDateSurv )
               CsLog( PadR( cSerie, Max( 3, Len( cSerie ) + 1 ) ) + PadR( cSiren, 9 ) + iif( lNom, "* ", "  " ) + ;
                      iif( cCA == cCALigne, "SURVEILLE  " + cCA + " (depuis le " + DToC( dLigne ) + ")", ;
                           "DOUBLE     " + cCA + " (meme societe que le dossier " + cCALigne + ")" ) + cDateSurv )
            ENDIF
         ENDIF
         DEB->( dbSkip() )
         LOOP
      ENDIF
      hVu[ cCle ] := ""

      hRes := { "SERIE" => cSerie, "CA" => cCA, "CODERELA" => cRela, "NOM_DEB" => cNom, ;
                "LIMITE" => iif( nPosLim > 0, DEB->( FieldGet( nPosLim ) ), NIL ), ;
                "SIREN_ORI" => cSirenOri, "SIREN" => cSiren, "DEB_RECNO" => DEB->( RecNo() ), ;
                "METHODE" => iif( lNom, "NOM", "SIREN" ), ;
                "ADR_DEB" => cAdr, "CP_DEB" => cCP, "VILLE_DEB" => cVille, ;
                "STATUT" => "", "HTTP" => 0, "MESSAGE" => "" }

      IF ! lNom .AND. ( Empty( cSiren ) .OR. ( lLuhn .AND. ! SirenValide( cSiren ) ) )
         hRes[ "STATUT" ]  := "INVALIDE"
         hRes[ "MESSAGE" ] := "SIREN/SIRET incorrect"
         EcritSuivi( hRes )
         Compte( hStat, "INVALIDE" )
         DEB->( dbSkip() )
         LOOP
      ENDIF

      /* --- portefeuille de la serie (cree si necessaire) --- */
      cPortNom := cPrefixe + cSerie
      hRes[ "PORTF_NOM" ] := cPortNom
      IF hb_HHasKey( hPort, Upper( cPortNom ) )
         cPortId := hPort[ Upper( cPortNom ) ]
      ELSE
         cPortId := CreePortefeuille( cPortNom, cSerie )
         /* memorise meme en cas d'echec ("") : un seul essai de creation par passage */
         hPort[ Upper( cPortNom ) ] := cPortId
      ENDIF
      IF Empty( cPortId )
         hRes[ "STATUT" ]  := "ERREUR"
         hRes[ "MESSAGE" ] := "Creation du portefeuille " + cPortNom + " impossible"
         EcritSuivi( hRes )
         Compte( hStat, "ERREUR" )
         DEB->( dbSkip() )
         LOOP
      ENDIF
      hRes[ "PORTF_ID" ] := cPortId

      /* --- recherche de la societe par SIREN, ou par nom + adresse --- */
      IF lNom
         lTrouve := RechercheParNom( cNom, cAdr, cCP, cVille, hRes )
      ELSE
         lTrouve := RechercheSociete( cSiren, hRes )
      ENDIF
      IF lTrouve
         /* --- ajout au portefeuille --- */
         AjouteSociete( cPortId, hRes )
      ENDIF

      EcritSuivi( hRes )
      Compte( hStat, hRes[ "STATUT" ] )
      hVu[ cCle ] := hRes[ "STATUT" ]      /* pour les doublons de ce dossier lus ensuite */
      /* dossier sous surveillance : date du jour dans le fichier des etats ([RETRAIT] CHAMP_DATE_SURVEIL) */
      cDateSurv := ""
      IF hRes[ "STATUT" ] == "AJOUTE" .OR. hRes[ "STATUT" ] == "DEJA"
         cDateSurv := NoteDateSurveil( cCA, hStat )
      ENDIF
      CsLog( PadR( cSerie, Max( 3, Len( cSerie ) + 1 ) ) + PadR( hRes[ "SIREN" ], 9 ) + iif( lNom, "* ", "  " ) + PadR( hRes[ "STATUT" ], 10 ) + " " + ;
           Left( hb_HGetDef( hRes, "CS_NOM", cNom ), 40 ) + "  -> " + cPortNom + ;
           iif( Empty( hRes[ "MESSAGE" ] ), "", "  (" + hRes[ "MESSAGE" ] + ")" ) + cDateSurv )

      nTraites++
      IF nMax > 0 .AND. nTraites >= nMax
         CsLog( "Limite MAX_DEBITEURS atteinte (" + hb_ntos( nMax ) + ")" )
         EXIT
      ENDIF
      IF nPause > 0
         hb_idleSleep( nPause )
      ENDIF
      DEB->( dbSkip() )
   ENDDO

   DEB->( dbCloseArea() )
   SUIVI->( dbCommit() )
   SUIVI->( dbCloseArea() )

   IF lIndex .AND. nSerie <= Len( aSeries )
      FinSerie( aSeries[ nSerie ], hCptSerie )     /* serie en cours a l'arret (fin, maximum, interruption) */
   ENDIF
   CsLog( "Bilan :" )
   LigneCompteurs( hCpt, cFiltre )
   FOR EACH k IN hb_HKeys( hStat )
      CsLog( "   " + PadR( k, 16 ) + Str( hStat[ k ], 7 ) )
   NEXT
   IF hb_HGetDef( hCpt, "LUES", 0 ) > 0 .AND. Empty( hStat )
      CsLog( "   Aucun debiteur transmis a Creditsafe : toutes les fiches lues ont ete ecartees (voir ci-dessus)." )
   ENDIF

   RETURN

/* Recherche la societe dans Creditsafe a partir du SIREN */
STATIC FUNCTION RechercheSociete( cSiren, hRes )

   LOCAL nStatus := 0, cResp := "", hJson, aComp, hC, hBest := NIL, k

   IF ! HttpJson( "GET", "/companies?countries=FR&regNo=" + cSiren + "&pageSize=20", NIL, @nStatus, @cResp, @hJson )
      hRes[ "STATUT" ]  := iif( nStatus == 404, "INTROUVABLE", "ERREUR" )
      hRes[ "HTTP" ]    := nStatus
      hRes[ "MESSAGE" ] := MessageErreur( cResp )
      RETURN .F.
   ENDIF

   aComp := JGet( hJson, "companies" )
   IF ! HB_ISARRAY( aComp ) .OR. Empty( aComp )
      hRes[ "STATUT" ]  := "INTROUVABLE"
      hRes[ "HTTP" ]    := nStatus
      hRes[ "MESSAGE" ] := "Aucune societe pour ce SIREN"
      RETURN .F.
   ENDIF
   hRes[ "NB_RESULT" ] := Len( aComp )

   /* 1) siege social du bon SIREN  2) societe active du bon SIREN  3) 1er du bon SIREN  4) 1er resultat */
   FOR EACH hC IN aComp
      IF Left( Chiffres( ToS( JGet( hC, "regNo" ) ) ), 9 ) == cSiren .AND. "HEAD" $ Upper( ToS( JGet( hC, "officeType" ) ) )
         hBest := hC
         EXIT
      ENDIF
   NEXT
   IF hBest == NIL
      FOR EACH hC IN aComp
         IF Left( Chiffres( ToS( JGet( hC, "regNo" ) ) ), 9 ) == cSiren .AND. Upper( ToS( JGet( hC, "status" ) ) ) == "ACTIVE"
            hBest := hC
            EXIT
         ENDIF
      NEXT
   ENDIF
   IF hBest == NIL
      FOR EACH hC IN aComp
         IF Left( Chiffres( ToS( JGet( hC, "regNo" ) ) ), 9 ) == cSiren
            hBest := hC
            EXIT
         ENDIF
      NEXT
   ENDIF
   IF hBest == NIL
      hBest := aComp[ 1 ]
      hRes[ "MESSAGE" ] := "SIREN Creditsafe different : " + ToS( JGet( hBest, "regNo" ) )
   ENDIF

   RemplitSociete( hRes, hBest )
   k := hRes[ "CS_ID" ]

   IF Empty( k )
      hRes[ "STATUT" ]  := "INTROUVABLE"
      hRes[ "MESSAGE" ] := "Reponse sans identifiant Creditsafe"
      RETURN .F.
   ENDIF

   RETURN .T.

/* Copie dans hRes les informations d'une societe renvoyee par /companies */
STATIC PROCEDURE RemplitSociete( hRes, hC )

   hRes[ "CS_ID" ]      := ToS( JGet( hC, "id" ) )
   hRes[ "SAFENO" ]     := ToS( JGet( hC, "safeNo" ) )
   hRes[ "CS_NOM" ]     := ToS( JGet( hC, "name" ) )
   hRes[ "CS_REGNO" ]   := ToS( JGet( hC, "regNo" ) )
   hRes[ "CS_ADRESSE" ] := ToS( JGet( hC, "address", "simpleValue" ) )
   hRes[ "CS_CP" ]      := ToS( JGet( hC, "address", "postCode" ) )
   hRes[ "CS_VILLE" ]   := ToS( JGet( hC, "address", "city" ) )
   hRes[ "CS_STATUT" ]  := ToS( JGet( hC, "status" ) )
   hRes[ "CS_TYPE" ]    := ToS( JGet( hC, "officeType" ) )

   RETURN

/* ==========================================================================
 *  RECHERCHE PAR NOM + ADRESSE (debiteurs sans SIREN)
 *
 *  1) GET /companies?countries=FR&name=<nom>&postCode=<cp>   (sinon &city=<ville>)
 *  2) chaque resultat recoit une note sur 100 :
 *        nom 60 + code postal 25 (departement 10) + ville 5 + rue/numero 10, -5 si societe inactive
 *  3) note >= SCORE_AUTO et nettement devant le 2e SIREN (ECART_MIN) -> societe retenue :
 *        on relit son SIREN par RechercheSociete (choix du siege), puis ajout au portefeuille
 *     note >= SCORE_MIN -> A_VERIFIER (proposition ecrite dans le suivi, rien n'est ajoute)
 *     sinon             -> INTROUVABLE
 * ========================================================================== */
STATIC FUNCTION RechercheParNom( cNom, cAdr, cCP, cVille, hRes )

   LOCAL nAuto    := Val( Cfg( "RECHERCHE", "SCORE_AUTO", "80" ) )
   LOCAL nMin     := Val( Cfg( "RECHERCHE", "SCORE_MIN", "55" ) )
   LOCAL nEcart   := Val( Cfg( "RECHERCHE", "ECART_MIN", "10" ) )
   LOCAL lNomSeul := Cfg( "RECHERCHE", "NOM_SEUL", "0" ) == "1"
   LOCAL nTaille  := Val( Cfg( "RECHERCHE", "NB_CANDIDATS", "20" ) )
   LOCAL cNomRech := NomPourRecherche( cNom )
   LOCAL aEssais := {}, cCrit, aComp := {}, nStatus := 0, cResp := "", lErreur := .F.
   LOCAL aNotes := {}, hC, aN, aBest, a2 := NIL, cSirTrouve, cMsg

   cCP := Chiffres( cCP )
   IF Len( cCP ) == 4
      cCP := "0" + cCP
   ENDIF
   IF Len( cCP ) != 5
      cCP := ""
   ENDIF
   IF nTaille < 1
      nTaille := 20
   ENDIF

   IF Empty( cNomRech )
      hRes[ "STATUT" ]  := "INTROUVABLE"
      hRes[ "MESSAGE" ] := "Nom du debiteur inexploitable pour la recherche"
      RETURN .F.
   ENDIF

   IF ! Empty( cCP )
      AAdd( aEssais, "&postCode=" + cCP )
   ENDIF
   IF ! Empty( cVille )
      AAdd( aEssais, "&city=" + UrlEncode( cVille ) )
   ENDIF
   IF lNomSeul .OR. Empty( aEssais )
      AAdd( aEssais, "" )
   ENDIF

   FOR EACH cCrit IN aEssais
      aComp := ChercheSocietes( "name=" + UrlEncode( cNomRech ) + cCrit, nTaille, @nStatus, @cResp, @lErreur )
      IF lErreur .OR. ! Empty( aComp )
         EXIT
      ENDIF
   NEXT
   hRes[ "HTTP" ] := nStatus

   IF lErreur
      hRes[ "STATUT" ]  := "ERREUR"
      hRes[ "MESSAGE" ] := "Recherche par nom : " + MessageErreur( cResp )
      RETURN .F.
   ENDIF
   IF Empty( aComp )
      hRes[ "STATUT" ]  := "INTROUVABLE"
      hRes[ "MESSAGE" ] := "Aucune societe pour ce nom et cette adresse"
      RETURN .F.
   ENDIF
   hRes[ "NB_RESULT" ] := Len( aComp )

   /* note de chaque candidat : { note, societe, SIREN } */
   FOR EACH hC IN aComp
      AAdd( aNotes, { NoteCandidat( cNom, cAdr, cCP, cVille, hC ), hC, Left( Chiffres( ToS( JGet( hC, "regNo" ) ) ), 9 ) } )
   NEXT
   ASort( aNotes,,, {| x, y | x[ 1 ] > y[ 1 ] } )
   aBest := aNotes[ 1 ]
   /* meilleur candidat d'une AUTRE societe (les etablissements d'un meme SIREN ne sont pas concurrents) */
   FOR EACH aN IN aNotes
      IF aN:__enumIndex() > 1 .AND. ( Empty( aBest[ 3 ] ) .OR. ! aN[ 3 ] == aBest[ 3 ] )
         a2 := aN
         EXIT
      ENDIF
   NEXT
   hRes[ "SCORE" ] := aBest[ 1 ]

   cMsg := "Nom/adresse note " + hb_ntos( aBest[ 1 ] ) + " : " + Candidat( aBest )
   IF a2 != NIL
      cMsg += " | 2e note " + hb_ntos( a2[ 1 ] ) + " : " + Candidat( a2 )
   ENDIF

   DO CASE
   CASE aBest[ 1 ] >= nAuto .AND. ( a2 == NIL .OR. aBest[ 1 ] - a2[ 1 ] >= nEcart )
      cSirTrouve := aBest[ 3 ]
      IF Len( cSirTrouve ) == 9
         /* on repart du SIREN trouve : choix du siege social comme pour un debiteur avec SIREN */
         hRes[ "SIREN" ] := cSirTrouve
         IF ! RechercheSociete( cSirTrouve, hRes )
            IF ! hRes[ "STATUT" ] == "INTROUVABLE"
               hRes[ "MESSAGE" ] := Left( hRes[ "MESSAGE" ] + " / " + cMsg, 200 )
               RETURN .F.
            ENDIF
            /* SIREN non relu : on garde la societe trouvee par le nom */
            RemplitSociete( hRes, aBest[ 2 ] )
            hRes[ "NB_RESULT" ] := Len( aComp )
            hRes[ "STATUT" ]    := ""
            hRes[ "HTTP" ]      := 200
         ENDIF
      ELSE
         RemplitSociete( hRes, aBest[ 2 ] )
      ENDIF
      hRes[ "MESSAGE" ] := cMsg
      IF Empty( hRes[ "CS_ID" ] )
         hRes[ "STATUT" ]  := "INTROUVABLE"
         hRes[ "MESSAGE" ] := "Reponse sans identifiant Creditsafe / " + cMsg
         RETURN .F.
      ENDIF
      RETURN .T.

   CASE aBest[ 1 ] >= nMin
      /* proposition a confirmer : ecrite dans le suivi, rien n'est ajoute a la surveillance */
      RemplitSociete( hRes, aBest[ 2 ] )
      hRes[ "SIREN" ]   := aBest[ 3 ]
      hRes[ "STATUT" ]  := "A_VERIFIER"
      hRes[ "MESSAGE" ] := cMsg + iif( aBest[ 1 ] >= nAuto, " (ecart insuffisant)", "" )

   OTHERWISE
      hRes[ "STATUT" ]  := "INTROUVABLE"
      hRes[ "MESSAGE" ] := "Aucun candidat suffisant. Meilleur : " + cMsg
   ENDCASE

   RETURN .F.

/* GET /companies (France) ; renvoie le tableau des societes. lErreur = vraie erreur (pas un simple "aucun resultat") */
STATIC FUNCTION ChercheSocietes( cCriteres, nTaille, nStatus, cResp, lErreur )

   LOCAL hJson, aComp

   lErreur := .F.
   IF ! HttpJson( "GET", "/companies?countries=FR&" + cCriteres + "&pageSize=" + hb_ntos( nTaille ), NIL, @nStatus, @cResp, @hJson )
      lErreur := nStatus != 404
      RETURN {}
   ENDIF
   aComp := JGet( hJson, "companies" )

   RETURN iif( HB_ISARRAY( aComp ), aComp, {} )

/* Libelle court d'un candidat pour le message du suivi */
STATIC FUNCTION Candidat( aN )

   RETURN AllTrim( ToS( JGet( aN[ 2 ], "name" ) ) ) + " (" + iif( Empty( aN[ 3 ] ), "sans SIREN", aN[ 3 ] ) + ") " + ;
          AllTrim( ToS( JGet( aN[ 2 ], "address", "postCode" ) ) ) + " " + AllTrim( ToS( JGet( aN[ 2 ], "address", "city" ) ) )

/* Note sur 100 d'une societe Creditsafe par rapport au debiteur */
STATIC FUNCTION NoteCandidat( cNom, cAdr, cCP, cVille, hC )

   LOCAL nNote, nSim, x, cCPc, cVilleN, cVilleC, aRue, aAdrC, nCommun := 0, cT

   /* nom : raison sociale, ou nom commercial s'il est plus proche */
   nSim := SimNom( cNom, ToS( JGet( hC, "name" ) ) )
   x := JGet( hC, "tradingNames" )
   IF HB_ISARRAY( x )
      AEval( x, {| t | nSim := Max( nSim, SimNom( cNom, iif( HB_ISHASH( t ), ToS( JGet( t, "name" ) ), ToS( t ) ) ) ) } )
   ENDIF
   nNote := nSim * 60

   /* code postal */
   cCPc := Chiffres( ToS( JGet( hC, "address", "postCode" ) ) )
   IF ! Empty( cCP ) .AND. Len( cCPc ) == 5
      DO CASE
      CASE cCPc == cCP
         nNote += 25
      CASE Left( cCPc, 2 ) == Left( cCP, 2 )
         nNote += 10
      ENDCASE
   ENDIF

   /* ville */
   cVilleN := NormTexte( cVille )
   cVilleC := NormTexte( ToS( JGet( hC, "address", "city" ) ) )
   IF ! Empty( cVilleN ) .AND. ! Empty( cVilleC ) .AND. ;
      ( cVilleN == cVilleC .OR. cVilleN $ cVilleC .OR. cVilleC $ cVilleN )
      nNote += 5
   ENDIF

   /* rue et numero : part des mots de l'adresse du debiteur retrouves dans l'adresse Creditsafe */
   aRue  := Mots( NormTexte( cAdr ), MotsVidesRue() )
   aAdrC := Mots( NormTexte( ToS( JGet( hC, "address", "simpleValue" ) ) + " " + ToS( JGet( hC, "address", "street" ) ) + ;
                  " " + ToS( JGet( hC, "address", "houseNo" ) ) ), MotsVidesRue() )
   IF ! Empty( aRue ) .AND. ! Empty( aAdrC )
      FOR EACH cT IN aRue
         IF AScan( aAdrC, {| c | c == cT } ) > 0
            nCommun++
         ENDIF
      NEXT
      nNote += 10 * nCommun / Len( aRue )
   ENDIF

   /* societe radiee / inactive : legerement penalisee */
   x := Upper( ToS( JGet( hC, "status" ) ) )
   IF ! Empty( x ) .AND. ! x == "ACTIVE"
      nNote -= 5
   ENDIF

   RETURN Max( 0, Min( 100, Round( nNote, 0 ) ) )

/* Similarite (0 a 1) entre deux raisons sociales, formes juridiques et mots vides retires */
STATIC FUNCTION SimNom( cA, cB )

   LOCAL aA := Mots( NormTexte( cA ), MotsVidesNom() )
   LOCAL aB := Mots( NormTexte( cB ), MotsVidesNom() )
   LOCAL cJA, cJB, nCommun := 0, cT, nSim

   IF Empty( aA ) .OR. Empty( aB )
      RETURN 0
   ENDIF
   cJA := ""
   AEval( aA, {| c | cJA += c } )
   cJB := ""
   AEval( aB, {| c | cJB += c } )
   IF cJA == cJB
      RETURN 1
   ENDIF

   FOR EACH cT IN aA
      IF AScan( aB, {| c | c == cT } ) > 0
         nCommun++
      ENDIF
   NEXT
   /* mots communs (Dice) */
   nSim := 2 * nCommun / ( Len( aA ) + Len( aB ) )
   /* un nom entierement contenu dans l'autre ("DUPONT" / "DUPONT ET FILS") */
   IF nCommun == Min( Len( aA ), Len( aB ) )
      nSim := Max( nSim, 0.8 )
   ENDIF
   /* fautes de frappe : bigrammes de caracteres */
   nSim := Max( nSim, DiceBigrammes( cJA, cJB ) )

   RETURN nSim

STATIC FUNCTION DiceBigrammes( cA, cB )

   LOCAL hA := { => }, i, nCommun := 0, cBi, nA := Len( cA ) - 1, nB := Len( cB ) - 1

   IF nA < 1 .OR. nB < 1
      RETURN 0
   ENDIF
   FOR i := 1 TO nA
      cBi := SubStr( cA, i, 2 )
      hA[ cBi ] := hb_HGetDef( hA, cBi, 0 ) + 1
   NEXT
   FOR i := 1 TO nB
      cBi := SubStr( cB, i, 2 )
      IF hb_HGetDef( hA, cBi, 0 ) > 0
         hA[ cBi ]--
         nCommun++
      ENDIF
   NEXT

   RETURN 2 * nCommun / ( nA + nB )

/* Nom envoye a Creditsafe : majuscules sans accents, forme juridique retiree */
STATIC FUNCTION NomPourRecherche( cNom )

   LOCAL aM := Mots( NormTexte( cNom ), MotsVidesNom() ), c := ""

   AEval( aM, {| x | c += iif( Empty( c ), "", " " ) + x } )
   IF Empty( c )
      c := NormTexte( cNom )
   ENDIF

   RETURN c

/* Majuscules, sans accents, seulement lettres / chiffres / espaces simples (codepage du programme -> FRWIN) */
STATIC FUNCTION NormTexte( c )

   /* equivalents ASCII des caracteres 192 a 223 de Windows-1252 (les minuscules 224-255 sont passees en majuscules) */
   LOCAL cTable := "AAAAAAACEEEEIIIIDNOOOOO OUUUUY S"
   LOCAL cRes := "", i, n, ch

   c := Upper( hb_Translate( ToS( c ), NIL, "FRWIN" ) )
   FOR i := 1 TO hb_BLen( c )
      n := hb_BPeek( c, i )
      DO CASE
      CASE ( n >= 48 .AND. n <= 57 ) .OR. ( n >= 65 .AND. n <= 90 )
         ch := Chr( n )
      CASE n >= 224 .AND. n < 255
         ch := SubStr( cTable, n - 223, 1 )
      CASE n >= 192
         ch := SubStr( cTable, n - 191, 1 )
      CASE n == 255 .OR. n == 159     /* Y trema */
         ch := "Y"
      CASE n == 140 .OR. n == 156     /* OE */
         ch := "OE"
      OTHERWISE
         ch := " "
      ENDCASE
      cRes += ch
   NEXT
   DO WHILE "  " $ cRes
      cRes := StrTran( cRes, "  ", " " )
   ENDDO

   RETURN AllTrim( cRes )

/* Mots d'un texte normalise, hors mots vides et lettres isolees */
STATIC FUNCTION Mots( c, hVides )

   LOCAL aRes := {}, cM

   FOR EACH cM IN hb_ATokens( c, " " )
      IF Len( cM ) > 1 .AND. ! hb_HHasKey( hVides, cM ) .AND. AScan( aRes, {| x | x == cM } ) == 0
         AAdd( aRes, cM )
      ENDIF
   NEXT

   RETURN aRes

STATIC FUNCTION MotsVidesNom()

   STATIC s_h := NIL
   LOCAL c

   IF s_h == NIL
      s_h := { => }
      FOR EACH c IN hb_ATokens( "SARL SAS SASU SA EURL SCI SNC SCP SCM SCS SCA SELARL SELAS SELAFA SELURL EARL GAEC GIE " + ;
                                "SCOP SCEA SEM SPL EI EIRL ME STE SOCIETE STES ETS ETABLISSEMENTS ETABLISSEMENT " + ;
                                "CIE COMPAGNIE ENTREPRISE ENTREPRISES ET LA LE LES DE DU DES AU AUX EN SUR PAR POUR " + ;
                                "UNIPERSONNELLE RESPONSABILITE LIMITEE ANONYME SIMPLIFIEE ACTIONS CIVILE IMMOBILIERE", " " )
         s_h[ c ] := .T.
      NEXT
   ENDIF

   RETURN s_h

STATIC FUNCTION MotsVidesRue()

   STATIC s_h := NIL
   LOCAL c

   IF s_h == NIL
      s_h := { => }
      FOR EACH c IN hb_ATokens( "RUE AVENUE AV AVE BOULEVARD BD BLD CHEMIN CHE CH ROUTE RTE PLACE PL ALLEE ALL IMPASSE IMP " + ;
                                "QUAI COURS CRS SQUARE SQ PASSAGE RESIDENCE RES LIEU DIT LD ZONE ZA ZI ZAC PARC BP CS " + ;
                                "CEDEX BIS TER DE DU DES LA LE LES ET AU AUX SAINT ST FRANCE", " " )
         s_h[ c ] := .T.
      NEXT
   ENDIF

   RETURN s_h

/* Encodage URL (UTF-8, RFC 3986) */
STATIC FUNCTION UrlEncode( c )

   LOCAL cU := hb_StrToUTF8( AllTrim( ToS( c ) ) ), cRes := "", i, n

   FOR i := 1 TO hb_BLen( cU )
      n := hb_BPeek( cU, i )
      IF ( n >= 48 .AND. n <= 57 ) .OR. ( n >= 65 .AND. n <= 90 ) .OR. ( n >= 97 .AND. n <= 122 ) .OR. ;
         n == 45 .OR. n == 46 .OR. n == 95 .OR. n == 126
         cRes += Chr( n )
      ELSE
         cRes += "%" + hb_NumToHex( n, 2 )
      ENDIF
   NEXT

   RETURN cRes

/* Ajoute la societe (connectId) au portefeuille */
STATIC PROCEDURE AjouteSociete( cPortId, hRes )

   LOCAL nStatus := 0, cResp := "", hJson, hBody, cMsg

   IF s_lSimul
      hRes[ "STATUT" ] := "SIMULE"
      RETURN
   ENDIF

   hBody := { "id" => hRes[ "CS_ID" ], ;
              "personalReference" => Left( iif( Empty( hRes[ "CA" ] ), hRes[ "CODERELA" ], hRes[ "CA" ] ), 50 ), ;
              "freeText" => Left( hRes[ "NOM_DEB" ], 100 ), ;
              "personalLimit" => LimitePerso( hRes[ "LIMITE" ] ) }

   HttpSchema( "POST", "/monitoring/portfolios/" + cPortId + "/companies", hBody, @nStatus, @cResp, @hJson )
   hRes[ "HTTP" ] := nStatus

   DO CASE
   CASE nStatus >= 200 .AND. nStatus < 300
      hRes[ "STATUT" ] := "AJOUTE"
   OTHERWISE
      cMsg := MessageErreur( cResp )
      IF nStatus == 409 .OR. "ALREADY" $ Upper( cMsg ) .OR. "EXIST" $ Upper( cMsg )
         hRes[ "STATUT" ] := "DEJA"
      ELSE
         hRes[ "STATUT" ] := "ERREUR"
      ENDIF
      hRes[ "MESSAGE" ] := cMsg
   ENDCASE

   RETURN

/* Cree un portefeuille et renvoie son identifiant */
STATIC FUNCTION CreePortefeuille( cNom, cSerie )

   LOCAL nStatus := 0, cResp := "", hJson, hBody, cId, aMails := {}, cMail, hP
   LOCAL cModele := Cfg( "PORTEFEUILLE", "PORTEFEUILLE_MODELE_REGLES", "" )

   IF s_lSimul
      CsLog( "[SIMULATION] creation du portefeuille " + cNom )
      RETURN "SIMUL-" + cSerie
   ENDIF

   FOR EACH cMail IN hb_ATokens( Cfg( "PORTEFEUILLE", "EMAILS", "" ), ";" )
      IF ! Empty( cMail )
         AAdd( aMails, AllTrim( cMail ) )
      ENDIF
   NEXT

   hBody := { "name" => cNom }
   IF ! Empty( aMails )
      hBody[ "emails" ] := aMails
   ENDIF

   IF ! HttpSchema( "POST", "/monitoring/portfolios", hBody, @nStatus, @cResp, @hJson )
      CsLog( "ERREUR creation portefeuille " + cNom + " : HTTP " + hb_ntos( nStatus ) + " " + MessageErreur( cResp ) )
      IF nStatus == 409
         /* existe deja : on retrouve son identifiant dans le suivi */
         cId := PortefeuilleSuivi( cNom )
         IF ! Empty( cId )
            CsLog( "   portefeuille " + cNom + " existant, id " + cId + " (repris du fichier de suivi)" )
         ENDIF
         RETURN cId
      ENDIF
      RETURN ""
   ENDIF

   cId := ToS( JFind( hJson, "portfolioId" ) )
   IF Empty( cId )
      cId := ToS( JFind( hJson, "id" ) )
   ENDIF
   IF Empty( cId )
      /* on relit la liste pour retrouver l'identifiant */
      hP := ListePortefeuilles()
      cId := hb_HGetDef( hP, Upper( cNom ), "" )
   ENDIF
   CsLog( "Portefeuille cree : " + cNom + " (id " + cId + ")" )

   IF ! Empty( cId ) .AND. ! Empty( cModele )
      CopieRegles( cModele, cId )
   ENDIF

   RETURN cId

/* Copie les regles d'evenements (alertes) d'un portefeuille modele */
STATIC PROCEDURE CopieRegles( cModele, cId )

   LOCAL cPays := Cfg( "PORTEFEUILLE", "PAYS_REGLES", "FR" )
   LOCAL nStatus := 0, cResp := "", hJson, xRegles, nSt2 := 0, cResp2 := ""

   IF ! HttpJson( "GET", "/monitoring/portfolios/" + cModele + "/eventRules/" + cPays, NIL, @nStatus, @cResp, @hJson )
      CsLog( "ATTENTION : lecture des regles du portefeuille modele " + cModele + " impossible (HTTP " + hb_ntos( nStatus ) + ")" )
      RETURN
   ENDIF
   xRegles := iif( HB_ISARRAY( hJson ), hJson, JGet( hJson, "data" ) )
   IF ! HB_ISARRAY( xRegles )
      xRegles := hJson
   ENDIF
   HttpJson( "PUT", "/monitoring/portfolios/" + cId + "/eventRules/" + cPays, xRegles, @nSt2, @cResp2 )
   CsLog( "Copie des regles " + cPays + " depuis " + cModele + " -> " + cId + " : HTTP " + hb_ntos( nSt2 ) + ;
        iif( nSt2 >= 200 .AND. nSt2 < 300, "", " " + MessageErreur( cResp2 ) ) )

   RETURN

/* Renvoie un hash  NOM_PORTEFEUILLE (majuscules) => id */
STATIC FUNCTION ListePortefeuilles()

   LOCAL hPort := { => }, nPage := 0, nSize := 100, nStatus := 0, cResp := "", hJson, aP, hP, nNew
   LOCAL cNom, cId, cPremiere := "", lPage1Essayee := .F.

   DO WHILE nPage < 100
      IF ! HttpJson( "GET", "/monitoring/portfolios?page=" + hb_ntos( nPage ) + "&pageSize=" + hb_ntos( nSize ), NIL, @nStatus, @cResp, @hJson )
         CsLog( "ERREUR lecture des portefeuilles : HTTP " + hb_ntos( nStatus ) + " " + MessageErreur( cResp ) )
         EXIT
      ENDIF
      IF Empty( cPremiere )
         cPremiere := cResp
      ENDIF
      /* tableau d'objets contenant "portfolioId", ou qu'il soit dans la reponse */
      aP := JFindTableau( hJson, "portfolioId" )
      IF Empty( aP )
         aP := JFindTableau( hJson, "id" )
      ENDIF
      IF Empty( aP )
         /* pagination a partir de 1 ? */
         IF nPage == 0 .AND. ! lPage1Essayee
            lPage1Essayee := .T.
            nPage := 1
            LOOP
         ENDIF
         EXIT
      ENDIF
      nNew := 0
      FOR EACH hP IN aP
         cNom := Upper( AllTrim( ToS( JGet( hP, "name" ) ) ) )
         cId  := ToS( JGet( hP, "portfolioId" ) )
         IF Empty( cId )
            cId := ToS( JGet( hP, "id" ) )
         ENDIF
         IF ! Empty( cNom ) .AND. ! hb_HHasKey( hPort, cNom )
            hPort[ cNom ] := cId
            nNew++
         ENDIF
      NEXT
      IF Len( aP ) < nSize .OR. nNew == 0
         EXIT
      ENDIF
      nPage++
   ENDDO
   CsLog( hb_ntos( Len( hPort ) ) + " portefeuille(s) existant(s) sur le compte" )
   IF Empty( hPort ) .AND. ! Empty( cPremiere )
      /* diagnostic : debut de la reponse brute */
      CsLog( "   reponse /monitoring/portfolios : " + Left( StrTran( StrTran( cPremiere, Chr( 13 ), " " ), Chr( 10 ), " " ), 400 ) )
   ENDIF

   RETURN hPort

/* Portefeuille deja connu dans le fichier de suivi (PORTF_NOM -> PORTF_ID) */
STATIC FUNCTION PortefeuilleSuivi( cNom )

   LOCAL cId := ""

   IF Select( "SUIVI" ) == 0
      RETURN ""
   ENDIF
   SUIVI->( ordSetFocus( "PORTF" ) )
   SUIVI->( dbSeek( PadR( cNom, 50 ) ) )
   DO WHILE ! SUIVI->( Eof() ) .AND. Upper( AllTrim( SUIVI->PORTF_NOM ) ) == Upper( cNom )
      IF ! Empty( SUIVI->PORTF_ID ) .AND. ! Left( SUIVI->PORTF_ID, 5 ) == "SIMUL"
         cId := AllTrim( SUIVI->PORTF_ID )
         EXIT
      ENDIF
      SUIVI->( dbSkip() )
   ENDDO

   RETURN cId

/* ==========================================================================
 *  2) RECUPERATION DES ALERTES
 * ========================================================================== */

STATIC PROCEDURE RecupereAlertes()

   LOCAL cFicAl    := CheminTravail( Cfg( "GENERAL", "FICHIER_ALERTES", "CsAlertes.dbf" ) )
   LOCAL cFicSuivi := CheminTravail( Cfg( "GENERAL", "FICHIER_SUIVI", "CsSuivi.dbf" ) )
   LOCAL cPrefixe  := Upper( Cfg( "PORTEFEUILLE", "PREFIXE_NOM", "DEB-" ) )
   LOCAL nJours    := Val( Cfg( "ALERTES", "JOURS", "30" ) )
   LOCAL lMarquer  := Cfg( "ALERTES", "MARQUER_TRAITEES", "0" ) == "1"
   LOCAL lNonTrt   := Cfg( "ALERTES", "SEULEMENT_NON_TRAITEES", "1" ) == "1"
   LOCAL nSize     := 100
   LOCAL hPort, hDeja := { => }, lSuivi := .F., cNom, cId, nPage, nStatus, cResp, hJson
   LOCAL aEv, hEv, cNotif, nNew, nTotal := 0, cUrl, hInfo, cDate, nSt2, cR2, lArret := .F.

   IF ! OuvreAlertes( cFicAl )
      RETURN
   ENDIF
   ALERT->( ordSetFocus( "NOTIF" ) )

   /* correspondance identifiant Creditsafe -> debiteur (fichier de suivi, tag CSID) */
   IF hb_FileExists( cFicSuivi )
      lSuivi := OuvreSuivi( cFicSuivi )
   ENDIF

   IF ! Authentifier()
      ALERT->( dbCloseArea() )
      IF lSuivi
         SUIVI->( dbCloseArea() )
      ENDIF
      RETURN
   ENDIF
   hPort := ListePortefeuilles()

   cDate := Transform( DToS( Date() - nJours ), "@R 9999-99-99" )
   CsLog( "Recherche des alertes depuis le " + cDate )
   PrepareArret()

   FOR EACH cNom IN hb_HKeys( hPort )
      IF lArret
         EXIT
      ENDIF
      IF ! Empty( cPrefixe ) .AND. ! Left( cNom, Len( cPrefixe ) ) == cPrefixe
         LOOP
      ENDIF
      cId := hPort[ cNom ]
      nPage := 0
      DO WHILE nPage < 500
         /* Echap ou fichier d'arret : on s'arrete entre deux pages (les alertes deja lues sont enregistrees) */
         IF DemandeArret()
            lArret := .T.
            EXIT
         ENDIF
         cUrl := "/monitoring/portfolios/" + cId + "/notificationEvents?startDate=" + cDate + ;
                 "&endDate=" + Transform( DToS( Date() + 1 ), "@R 9999-99-99" ) + ;
                 "&page=" + hb_ntos( nPage ) + "&pageSize=" + hb_ntos( nSize ) + ;
                 iif( lNonTrt, "&isProcessed=false", "" )
         nStatus := 0
         cResp   := ""
         hJson   := NIL
         IF ! HttpJson( "GET", cUrl, NIL, @nStatus, @cResp, @hJson )
            CsLog( "ERREUR alertes portefeuille " + cNom + " : HTTP " + hb_ntos( nStatus ) + " " + MessageErreur( cResp ) )
            EXIT
         ENDIF
         aEv := iif( HB_ISARRAY( hJson ), hJson, JGet( hJson, "data" ) )
         IF ! HB_ISARRAY( aEv )
            aEv := JGet( hJson, "notificationEvents" )
         ENDIF
         IF ! HB_ISARRAY( aEv ) .OR. Empty( aEv )
            EXIT
         ENDIF
         nNew := 0
         FOR EACH hEv IN aEv
            cNotif := ToS( JGet( hEv, "notificationEventId" ) )
            IF Empty( cNotif ) .OR. hb_HHasKey( hDeja, cNotif ) .OR. ALERT->( dbSeek( PadR( cNotif, 40 ) ) )
               LOOP
            ENDIF
            hDeja[ cNotif ] := .T.
            nNew++
            hInfo := InfoDebiteur( ToS( JGet( hEv, "company", "id" ) ) )

            ALERT->( dbAppend() )
            ALERT->NOTIF_ID   := cNotif
            ALERT->EVENT_ID   := ToS( JGet( hEv, "eventId" ) )
            ALERT->DATE_EVT   := Left( ToS( JGet( hEv, "eventDate" ) ), 25 )
            ALERT->D_EVT      := hb_SToD( StrTran( Left( ToS( JGet( hEv, "eventDate" ) ), 10 ), "-", "" ) )
            ALERT->PORTF_ID   := cId
            ALERT->PORTF_NOM  := cNom
            ALERT->CS_ID      := ToS( JGet( hEv, "company", "id" ) )
            ALERT->SAFENO     := ToS( JGet( hEv, "company", "safeNumber" ) )
            ALERT->CS_NOM     := ToS( JGet( hEv, "company", "name" ) )
            ALERT->SIREN      := hb_HGetDef( hInfo, "SIREN", "" )
            ALERT->SERIE      := hb_HGetDef( hInfo, "SERIE", "" )
            ALERT->CA         := hb_HGetDef( hInfo, "CA", "" )
            ALERT->CODERELA   := hb_HGetDef( hInfo, "CODERELA", "" )
            ALERT->RULECODE   := ToS( JGet( hEv, "ruleCode" ) )
            ALERT->LIBELLE    := PremierNonVide( { JGet( hEv, "ruleName" ), JGet( hEv, "ruleDescription" ), JGet( hEv, "eventDescription" ), JGet( hEv, "localEventCode" ) } )
            ALERT->ANC_VAL    := ToS( JGet( hEv, "oldValue" ) )
            ALERT->NOUV_VAL   := ToS( JGet( hEv, "newValue" ) )
            ALERT->DATE_RECUP := Date()
            ALERT->TRAITEE    := .F.
            ALERT->( dbCommit() )
            nTotal++

            IF lMarquer
               nSt2 := 0
               cR2  := ""
               HttpJson( "PATCH", "/monitoring/portfolios/" + cId + "/notificationEvents/" + cNotif, ;
                         { "isProcessed" => .T. }, @nSt2, @cR2 )
               ALERT->TRAITEE := nSt2 >= 200 .AND. nSt2 < 300
               ALERT->( dbCommit() )
            ENDIF
            ALERT->( dbUnlock() )
         NEXT
         IF Len( aEv ) < nSize .OR. nNew == 0
            EXIT
         ENDIF
         nPage++
      ENDDO
   NEXT

   ALERT->( dbCommit() )
   ALERT->( dbCloseArea() )
   IF lSuivi
      SUIVI->( dbCloseArea() )
   ENDIF
   CsLog( hb_ntos( nTotal ) + " nouvelle(s) alerte(s) enregistree(s) dans " + cFicAl )

   RETURN

/* ==========================================================================
 *  3) TEST
 * ========================================================================== */

STATIC PROCEDURE TestConnexion()

   LOCAL hPort, k

   IF Authentifier()
      hPort := ListePortefeuilles()
      FOR EACH k IN hb_HKeys( hPort )
         CsLog( "   " + PadR( hPort[ k ], 12 ) + k )
      NEXT
   ENDIF

   RETURN

/* ==========================================================================
 *  HTTP / JSON
 * ========================================================================== */

STATIC FUNCTION Authentifier()

   LOCAL cUser := GetEnv( "CREDITSAFE_USER" ), cPass := GetEnv( "CREDITSAFE_PASSWORD" )
   LOCAL nStatus := 0, cResp := "", hJson

   IF Empty( cUser )
      cUser := Cfg( "API", "UTILISATEUR", "" )
   ENDIF
   IF Empty( cPass )
      cPass := Cfg( "API", "MOT_DE_PASSE", "" )
   ENDIF
   IF Empty( cUser ) .OR. Empty( cPass )
      CsLog( "ERREUR : identifiants Creditsafe absents ([API] UTILISATEUR / MOT_DE_PASSE ou variables CREDITSAFE_USER / CREDITSAFE_PASSWORD)" )
      RETURN .F.
   ENDIF

   s_cToken := ""
   IF HttpJson( "POST", "/authenticate", { "username" => cUser, "password" => cPass }, @nStatus, @cResp, @hJson, .T. )
      s_cToken := ToS( JGet( hJson, "token" ) )
   ENDIF
   IF Empty( s_cToken )
      CsLog( "ERREUR authentification Creditsafe : HTTP " + hb_ntos( nStatus ) + " " + MessageErreur( cResp ) )
      RETURN .F.
   ENDIF
   CsLog( "Authentification Creditsafe OK" )

   RETURN .T.

/* Appel HTTP + decodage JSON. Renvoie .T. si statut 2xx */
STATIC FUNCTION HttpJson( cMethod, cPath, xBody, nStatus, cResp, hJson, lAuth )

   LOCAL oHttp, cUrl := s_cBaseUrl + cPath, nEssai := 0, cBody, oErr
   LOCAL nTimeout := Val( Cfg( "API", "TIMEOUT_S", "60" ) ) * 1000

   hb_default( @lAuth, .F. )
   cBody := iif( xBody == NIL, NIL, hb_jsonEncode( xBody ) )

   DO WHILE .T.
      nEssai++
      nStatus := 0
      cResp   := ""
      hJson   := NIL
      BEGIN SEQUENCE WITH {| e | Break( e ) }
         oHttp := win_oleCreateObject( "MSXML2.ServerXMLHTTP.6.0" )
         oHttp:setTimeouts( 15000, 15000, nTimeout, nTimeout )
         oHttp:Open( cMethod, cUrl, .F. )
         oHttp:setRequestHeader( "Accept", "application/json" )
         IF cBody != NIL
            oHttp:setRequestHeader( "Content-Type", "application/json; charset=utf-8" )
         ENDIF
         IF ! lAuth .AND. ! Empty( s_cToken )
            oHttp:setRequestHeader( "Authorization", "Bearer " + s_cToken )
         ENDIF
         IF cBody == NIL
            oHttp:Send()
         ELSE
            oHttp:Send( cBody )
         ENDIF
         nStatus := oHttp:Status
         cResp   := oHttp:ResponseText
      RECOVER USING oErr
         nStatus := -1
         cResp   := "Erreur reseau : " + iif( HB_ISOBJECT( oErr ), ToS( oErr:description ) + " " + ToS( oErr:operation ), "" )
      END SEQUENCE
      oHttp := NIL

      /* jeton expire -> on se reauthentifie une fois */
      IF nStatus == 401 .AND. ! lAuth .AND. nEssai == 1
         IF Authentifier()
            LOOP
         ENDIF
      ENDIF
      /* trop de requetes / erreur serveur / reseau -> on reessaie */
      IF ( nStatus == 429 .OR. nStatus >= 500 .OR. nStatus == -1 ) .AND. nEssai <= 3
         CsLog( "   HTTP " + hb_ntos( nStatus ) + " sur " + cMethod + " " + cPath + " - nouvel essai dans " + hb_ntos( nEssai * 5 ) + " s" )
         hb_idleSleep( nEssai * 5 )
         LOOP
      ENDIF
      EXIT
   ENDDO

   IF ! Empty( cResp )
      BEGIN SEQUENCE WITH {| e | Break( e ) }
         hJson := hb_jsonDecode( cResp )
      RECOVER
         hJson := NIL
      END SEQUENCE
   ENDIF

   RETURN nStatus >= 200 .AND. nStatus < 300

/* Comme HttpJson, mais si l'API repond 400 "properties which are not allowed by the schema: [...]"
   on retire ces proprietes du corps et on renvoie la requete (3 essais maximum). */
STATIC FUNCTION HttpSchema( cMethod, cPath, hBody, nStatus, cResp, hJson )

   LOCAL lOk, nEssai, nPos, cListe, cProp, lRetire

   FOR nEssai := 1 TO 3
      lOk := HttpJson( cMethod, cPath, hBody, @nStatus, @cResp, @hJson )
      IF lOk .OR. nStatus != 400 .OR. ! HB_ISHASH( hBody )
         EXIT
      ENDIF
      /* propriete obligatoire manquante -> ajoutee vide */
      nPos := At( "MISSING REQUIRED PROPERTIES", Upper( cResp ) )
      IF nPos > 0
         cListe := SubStr( cResp, nPos )
         cListe := SubStr( cListe, At( "[", cListe ) + 1 )
         cListe := Left( cListe, At( "]", cListe ) - 1 )
         lRetire := .F.
         FOR EACH cProp IN hb_ATokens( StrTran( StrTran( cListe, '\"', "" ), '"', "" ), "," )
            cProp := AllTrim( cProp )
            IF ! Empty( cProp ) .AND. ! hb_HHasKey( hBody, cProp )
               hBody[ cProp ] := ""
               CsLog( "   champ obligatoire '" + cProp + "' ajoute (vide) sur " + cPath )
               lRetire := .T.
            ENDIF
         NEXT
         IF lRetire
            LOOP
         ENDIF
         EXIT
      ENDIF
      /* personalLimit attendu en nombre -> conversion */
      IF "INSTANCE TYPE" $ Upper( cResp ) .AND. hb_HHasKey( hBody, "personalLimit" ) .AND. HB_ISSTRING( hBody[ "personalLimit" ] )
         hBody[ "personalLimit" ] := Val( hBody[ "personalLimit" ] )
         CsLog( "   personalLimit envoye en numerique sur " + cPath )
         LOOP
      ENDIF
      nPos := At( "NOT ALLOWED BY THE SCHEMA", Upper( cResp ) )
      IF nPos == 0
         EXIT
      ENDIF
      cListe := SubStr( cResp, nPos )
      cListe := SubStr( cListe, At( "[", cListe ) + 1 )
      cListe := Left( cListe, At( "]", cListe ) - 1 )
      lRetire := .F.
      FOR EACH cProp IN hb_ATokens( StrTran( StrTran( cListe, '\"', "" ), '"', "" ), "," )
         cProp := AllTrim( cProp )
         IF ! Empty( cProp ) .AND. hb_HHasKey( hBody, cProp )
            hb_HDel( hBody, cProp )
            CsLog( "   champ '" + cProp + "' refuse par l'API sur " + cPath + " : retire" )
            lRetire := .T.
         ENDIF
      NEXT
      IF ! lRetire
         EXIT
      ENDIF
   NEXT

   RETURN lOk

/* personalLimit (obligatoire pour l'API) : champ [CHAMPS] LIMITE du debiteur,
   sinon [PORTEFEUILLE] LIMITE_PERSONNELLE, sinon chaine vide */
STATIC FUNCTION LimitePerso( xLimite )

   LOCAL cVal

   IF HB_ISNUMERIC( xLimite ) .AND. xLimite > 0
      RETURN hb_ntos( Int( xLimite ) )
   ENDIF
   IF HB_ISSTRING( xLimite ) .AND. ! Empty( Chiffres( xLimite ) )
      RETURN Chiffres( xLimite )
   ENDIF
   cVal := Chiffres( Cfg( "PORTEFEUILLE", "LIMITE_PERSONNELLE", "" ) )

   RETURN cVal

STATIC FUNCTION MessageErreur( cResp )

   LOCAL h, c := ""

   IF Empty( cResp )
      RETURN ""
   ENDIF
   BEGIN SEQUENCE WITH {| e | Break( e ) }
      h := hb_jsonDecode( cResp )
   RECOVER
      h := NIL
   END SEQUENCE
   IF HB_ISHASH( h )
      c := AllTrim( ToS( JGet( h, "message" ) ) + " " + ToS( JGet( h, "details" ) ) + " " + ToS( JGet( h, "error" ) ) )
   ENDIF
   IF Empty( c )
      c := cResp
   ENDIF

   RETURN Left( StrTran( StrTran( c, Chr( 13 ), " " ), Chr( 10 ), " " ), 200 )

/* Acces a un element JSON :  JGet( h, "address", "city" ) - insensible a la casse */
STATIC FUNCTION JGet( x, ... )

   LOCAL aK := hb_AParams(), i

   FOR i := 2 TO Len( aK )
      DO CASE
      CASE HB_ISHASH( x )
         x := HGetCI( x, aK[ i ] )
      CASE HB_ISARRAY( x ) .AND. HB_ISNUMERIC( aK[ i ] ) .AND. aK[ i ] >= 1 .AND. aK[ i ] <= Len( x )
         x := x[ aK[ i ] ]
      OTHERWISE
         RETURN NIL
      ENDCASE
   NEXT

   RETURN x

/* Recherche recursive du premier tableau d'objets dont le 1er element contient cKey */
STATIC FUNCTION JFindTableau( x, cKey )

   LOCAL v, r

   IF HB_ISARRAY( x )
      IF ! Empty( x ) .AND. HB_ISHASH( x[ 1 ] ) .AND. HGetCI( x[ 1 ], cKey ) != NIL
         RETURN x
      ENDIF
      FOR EACH v IN x
         r := JFindTableau( v, cKey )
         IF ! Empty( r )
            RETURN r
         ENDIF
      NEXT
   ELSEIF HB_ISHASH( x )
      FOR EACH v IN x
         r := JFindTableau( v, cKey )
         IF ! Empty( r )
            RETURN r
         ENDIF
      NEXT
   ENDIF

   RETURN {}

/* Recherche recursive d'une cle a n'importe quel niveau */
STATIC FUNCTION JFind( x, cKey )

   LOCAL v, r

   IF HB_ISHASH( x )
      r := HGetCI( x, cKey )
      IF r != NIL
         RETURN r
      ENDIF
      FOR EACH v IN x
         r := JFind( v, cKey )
         IF r != NIL
            RETURN r
         ENDIF
      NEXT
   ELSEIF HB_ISARRAY( x )
      FOR EACH v IN x
         r := JFind( v, cKey )
         IF r != NIL
            RETURN r
         ENDIF
      NEXT
   ENDIF

   RETURN NIL

STATIC FUNCTION HGetCI( h, cKey )

   LOCAL k

   IF ! HB_ISSTRING( cKey )
      RETURN NIL
   ENDIF
   IF hb_HHasKey( h, cKey )
      RETURN h[ cKey ]
   ENDIF
   FOR EACH k IN hb_HKeys( h )
      IF HB_ISSTRING( k ) .AND. Lower( k ) == Lower( cKey )
         RETURN h[ k ]
      ENDIF
   NEXT

   RETURN NIL

/* ==========================================================================
 *  FICHIERS DBF
 * ========================================================================== */

STATIC FUNCTION OuvreSuivi( cFic )

   LOCAL aStruct := { ;
      { "DATE_TRT",   "D",   8, 0 }, ;
      { "HEURE",      "C",   8, 0 }, ;
      { "MODE",       "C",   6, 0 }, ;
      { "SERIE",      "C",   Max( 2, LongGroupe() ), 0 }, ;
      { "CA",         "C",  20, 0 }, ;
      { "CODERELA",   "C",  20, 0 }, ;
      { "NOM_DEB",    "C",  60, 0 }, ;
      { "DEB_RECNO",  "N",  10, 0 }, ;
      { "ADR_DEB",    "C",  80, 0 }, ;
      { "CP_DEB",     "C",  10, 0 }, ;
      { "VILLE_DEB",  "C",  50, 0 }, ;
      { "METHODE",    "C",   5, 0 }, ;
      { "SCORE",      "N",   3, 0 }, ;
      { "SIREN_ORI",  "C",  20, 0 }, ;
      { "SIREN",      "C",   9, 0 }, ;
      { "CS_ID",      "C",  30, 0 }, ;
      { "SAFENO",     "C",  20, 0 }, ;
      { "CS_REGNO",   "C",  20, 0 }, ;
      { "CS_NOM",     "C",  80, 0 }, ;
      { "CS_ADRESSE", "C", 120, 0 }, ;
      { "CS_CP",      "C",  10, 0 }, ;
      { "CS_VILLE",   "C",  50, 0 }, ;
      { "CS_STATUT",  "C",  30, 0 }, ;
      { "CS_TYPE",    "C",  30, 0 }, ;
      { "NB_RESULT",  "N",   3, 0 }, ;
      { "PORTF_NOM",  "C",  50, 0 }, ;
      { "PORTF_ID",   "C",  20, 0 }, ;
      { "STATUT",     "C",  12, 0 }, ;
      { "HTTP",       "N",   4, 0 }, ;
      { "MESSAGE",    "C", 200, 0 } }

   RETURN OuvreOuCree( cFic, aStruct, "SUIVI", { ;
      { "CLE",   "SERIE+SIREN_ORI" }, ;
      { "SIREN", "SIREN" }, ;
      { "CSID",  "CS_ID" }, ;
      { "PORTF", "PORTF_NOM+SIREN" } } )

STATIC FUNCTION OuvreAlertes( cFic )

   LOCAL aStruct := { ;
      { "NOTIF_ID",   "C",  40, 0 }, ;
      { "EVENT_ID",   "C",  20, 0 }, ;
      { "DATE_EVT",   "C",  25, 0 }, ;
      { "D_EVT",      "D",   8, 0 }, ;
      { "PORTF_ID",   "C",  20, 0 }, ;
      { "PORTF_NOM",  "C",  50, 0 }, ;
      { "CS_ID",      "C",  30, 0 }, ;
      { "SAFENO",     "C",  20, 0 }, ;
      { "CS_NOM",     "C",  80, 0 }, ;
      { "SIREN",      "C",   9, 0 }, ;
      { "SERIE",      "C",   Max( 2, LongGroupe() ), 0 }, ;
      { "CA",         "C",  20, 0 }, ;
      { "CODERELA",   "C",  20, 0 }, ;
      { "RULECODE",   "C",  10, 0 }, ;
      { "LIBELLE",    "C", 100, 0 }, ;
      { "ANC_VAL",    "C", 100, 0 }, ;
      { "NOUV_VAL",   "C", 100, 0 }, ;
      { "DATE_RECUP", "D",   8, 0 }, ;
      { "TRAITEE",    "L",   1, 0 } }

   RETURN OuvreOuCree( cFic, aStruct, "ALERT", { ;
      { "NOTIF", "NOTIF_ID" }, ;
      { "SIREN", "SIREN+DTOS(D_EVT)" }, ;
      { "DATE",  "DTOS(D_EVT)" }, ;
      { "CSID",  "CS_ID" } } )

/* Ouvre (ou cree) un DBF en SIXCDX / codepage DBF, avec son index CDX de production.
   Les tags manquants sont crees (ouverture exclusive le temps de la creation). */
STATIC FUNCTION OuvreOuCree( cFic, aStruct, cAlias, aTags )

   LOCAL lOk := .T., cCdp := CdpDbf(), aManque := {}, aT, oErr

   BEGIN SEQUENCE WITH {| e | Break( e ) }
      IF ! hb_FileExists( cFic )
         dbCreate( cFic, aStruct, "SIXCDX", NIL, NIL, NIL, cCdp )   /* NIL : cree sans ouvrir */
         CsLog( "Fichier cree : " + cFic + " (SIXCDX, " + cCdp + ")" )
      ENDIF
      dbUseArea( .T., "SIXCDX", cFic, cAlias, .T., .F., cCdp )
      /* fichier d'une version precedente : champs manquants -> structure mise a jour */
      IF AScan( aStruct, {| a | ChampAElargir( cAlias, a ) } ) > 0
         ( cAlias )->( dbCloseArea() )
         MetAJourStructure( cFic, aStruct, cCdp )
         dbUseArea( .T., "SIXCDX", cFic, cAlias, .T., .F., cCdp )
      ENDIF
      FOR EACH aT IN aTags
         IF ( cAlias )->( ordNumber( aT[ 1 ] ) ) == 0
            AAdd( aManque, aT )
         ENDIF
      NEXT
      IF ! Empty( aManque )
         ( cAlias )->( dbCloseArea() )
         dbUseArea( .T., "SIXCDX", cFic, cAlias, .F., .F., cCdp )
         FOR EACH aT IN aManque
            ( cAlias )->( ordCreate( NIL, aT[ 1 ], aT[ 2 ], hb_macroBlock( aT[ 2 ] ) ) )
            CsLog( "Index cree : " + hb_FNameExtSet( cFic, ".cdx" ) + " tag " + aT[ 1 ] + " = " + aT[ 2 ] )
         NEXT
         ( cAlias )->( dbCloseArea() )
         dbUseArea( .T., "SIXCDX", cFic, cAlias, .T., .F., cCdp )
      ENDIF
      ( cAlias )->( ordSetFocus( 0 ) )
   RECOVER USING oErr
      CsLog( "ERREUR : impossible d'ouvrir/creer/indexer " + cFic + ;
             iif( Empty( aManque ), "", " (creation d'index : le fichier doit etre libre)" ) + ;
             " - " + iif( HB_ISOBJECT( oErr ), ToS( oErr:description ) + " " + ToS( oErr:operation ) + " " + ToS( oErr:filename ), ToS( oErr ) ) )
      IF Select( cAlias ) > 0
         ( cAlias )->( dbCloseArea() )
      ENDIF
      lOk := .F.
   END SEQUENCE

   RETURN lOk

/* Ajoute les champs manquants : le fichier est renomme en <nom>_av.dbf (+ .cdx),
   recree avec la nouvelle structure, puis les enregistrements sont recopies champ par champ.
   Le fichier doit etre libre (ouverture exclusive). Les index sont recrees ensuite par OuvreOuCree. */
STATIC PROCEDURE MetAJourStructure( cFic, aStruct, cCdp )

   LOCAL cAv    := hb_FNameMerge( hb_FNameDir( cFic ), hb_FNameName( cFic ) + "_av", hb_FNameExt( cFic ) )
   LOCAL cCdx   := hb_FNameExtSet( cFic, ".cdx" )
   LOCAL cCdxAv := hb_FNameExtSet( cAv, ".cdx" )
   LOCAL i, nPos, nNb := 0

   /* verifie que personne n'utilise le fichier */
   dbUseArea( .T., "SIXCDX", cFic, "MAJ_OLD", .F., .F., cCdp )
   MAJ_OLD->( dbCloseArea() )

   FErase( cAv )
   FErase( cCdxAv )
   IF FRename( cFic, cAv ) != 0
      Break( "renommage impossible" )
   ENDIF
   IF hb_FileExists( cCdx ) .AND. FRename( cCdx, cCdxAv ) != 0
      FRename( cAv, cFic )
      Break( "renommage de l'index impossible" )
   ENDIF

   dbCreate( cFic, aStruct, "SIXCDX", NIL, NIL, NIL, cCdp )   /* NIL : cree sans ouvrir */
   dbUseArea( .T., "SIXCDX", cFic, "MAJ_NEW", .F., .F., cCdp )
   dbUseArea( .T., "SIXCDX", cAv, "MAJ_OLD", .F., .F., cCdp )
   MAJ_OLD->( ordSetFocus( 0 ) )
   MAJ_OLD->( dbGoTop() )
   DO WHILE ! MAJ_OLD->( Eof() )
      MAJ_NEW->( dbAppend() )
      FOR i := 1 TO MAJ_NEW->( FCount() )
         nPos := MAJ_OLD->( FieldPos( MAJ_NEW->( FieldName( i ) ) ) )
         IF nPos > 0
            MAJ_NEW->( FieldPut( i, MAJ_OLD->( FieldGet( nPos ) ) ) )
         ENDIF
      NEXT
      nNb++
      MAJ_OLD->( dbSkip() )
   ENDDO
   MAJ_NEW->( dbCommit() )
   MAJ_NEW->( dbCloseArea() )
   MAJ_OLD->( dbCloseArea() )
   CsLog( "Structure mise a jour : " + cFic + " (" + hb_ntos( nNb ) + " enregistrements recopies, ancienne version : " + cAv + ")" )

   RETURN

/* .T. si le champ manque, ou si c'est un champ caractere plus court que la structure attendue
   (ex. SERIE elargie a 7 caracteres pour les portefeuilles par mois) */
STATIC FUNCTION ChampAElargir( cAlias, aChamp )

   LOCAL nPos := ( cAlias )->( FieldPos( aChamp[ DBS_NAME ] ) )

   IF nPos == 0
      RETURN .T.
   ENDIF

   RETURN aChamp[ DBS_TYPE ] == "C" .AND. ( cAlias )->( dbFieldInfo( DBS_LEN, nPos ) ) < aChamp[ DBS_LEN ]

STATIC FUNCTION CdpDbf()
   RETURN Upper( Cfg( "GENERAL", "CODEPAGE_DBF", "FR850" ) )

/* .T. si la serie + SIREN a deja ete traitee avec succes (mode REEL).
   Recherche par nom : les INTROUVABLE et A_VERIFIER ne sont pas relances
   (corriger le nom / l'adresse, renseigner le SIREN, ou supprimer la ligne du suivi pour relancer). */
STATIC FUNCTION DejaTraite( cSerie, cSirenOri, lNom, cStatut, cCALigne, dLigne )

   LOCAL cCle := PadR( cSerie, Len( SUIVI->SERIE ) ) + PadR( cSirenOri, Len( SUIVI->SIREN_ORI ) ), lDeja := .F.
   LOCAL aFinis := iif( lNom, { "AJOUTE", "DEJA", "INVALIDE", "INTROUVABLE", "A_VERIFIER", "REJETE" }, { "AJOUTE", "DEJA", "INVALIDE" } )

   /* lignes de la cle dans l'ordre d'ecriture : la derniere qui compte decide
      (une ligne RETIRE, retrait de la surveillance, permet un nouvel ajout) */
   SUIVI->( ordSetFocus( "CLE" ) )
   SUIVI->( dbSeek( cCle ) )
   DO WHILE ! SUIVI->( Eof() ) .AND. SUIVI->SERIE + SUIVI->SIREN_ORI == cCle
      IF AllTrim( SUIVI->MODE ) == "REEL"
         IF AScan( aFinis, AllTrim( SUIVI->STATUT ) ) > 0
            lDeja := .T.
         ELSEIF AllTrim( SUIVI->STATUT ) == "RETIRE"
            lDeja := .F.
         ENDIF
         IF AScan( aFinis, AllTrim( SUIVI->STATUT ) ) > 0 .OR. AllTrim( SUIVI->STATUT ) == "RETIRE"
            /* derniere ligne qui compte : statut, dossier et date (date de surveillance des doublons) */
            cStatut  := AllTrim( SUIVI->STATUT )
            cCALigne := AllTrim( SUIVI->CA )
            dLigne   := SUIVI->DATE_TRT
         ENDIF
      ENDIF
      SUIVI->( dbSkip() )
   ENDDO

   RETURN lDeja

/* Debiteur correspondant a un identifiant Creditsafe (tag CSID du suivi) */
STATIC FUNCTION InfoDebiteur( cCsId )

   IF Select( "SUIVI" ) == 0 .OR. Empty( cCsId )
      RETURN { => }
   ENDIF
   SUIVI->( ordSetFocus( "CSID" ) )
   IF SUIVI->( dbSeek( PadR( cCsId, 30 ) ) )
      RETURN { "SIREN" => SUIVI->SIREN, "SERIE" => SUIVI->SERIE, ;
               "CA" => SUIVI->CA, "CODERELA" => SUIVI->CODERELA }
   ENDIF

   RETURN { => }

STATIC PROCEDURE EcritSuivi( hRes )

   LOCAL k, nPos, xVal

   SUIVI->( dbAppend() )
   SUIVI->DATE_TRT := Date()
   SUIVI->HEURE    := Time()
   SUIVI->MODE     := iif( s_lSimul, "SIMUL", "REEL" )
   FOR EACH k IN hb_HKeys( hRes )
      nPos := SUIVI->( FieldPos( k ) )
      IF nPos > 0
         xVal := hRes[ k ]
         IF SUIVI->( dbFieldInfo( DBS_TYPE, nPos ) ) == "C"
            xVal := ToS( xVal )
         ENDIF
         SUIVI->( FieldPut( nPos, xVal ) )
      ENDIF
   NEXT
   SUIVI->( dbCommit() )
   SUIVI->( dbUnlock() )

   RETURN

/* ==========================================================================
 *  OUTILS
 * ========================================================================== */

STATIC FUNCTION ChargeConfig( cIni, lSC )

   hb_default( @lSC, .F. )
   s_cIniFile := cIni
   IF ! hb_FileExists( cIni )
      IF ! Empty( hb_FNameDir( cIni ) ) .AND. ! hb_DirExists( hb_FNameDir( cIni ) )
         hb_DirBuild( hb_FNameDir( cIni ) )
      ENDIF
      hb_MemoWrit( cIni, IniParDefaut( lSC ) )
      OutStd( "Fichier de parametres cree : " + cIni + hb_eol() + ;
              "Completez-le (identifiants Creditsafe, champs) puis relancez." + hb_eol() )
      RETURN .F.
   ENDIF
   s_hIni := hb_iniRead( cIni, .F. )
   IF ! HB_ISHASH( s_hIni )
      OutStd( "Fichier de parametres illisible : " + cIni + hb_eol() )
      RETURN .F.
   ENDIF

   RETURN .T.

/* Lecture d'un parametre (section / cle insensibles a la casse) */
STATIC FUNCTION Cfg( cSection, cCle, cDefaut )

   LOCAL hSec := HGetCI( s_hIni, cSection ), x

   IF HB_ISHASH( hSec )
      x := HGetCI( hSec, cCle )
      IF HB_ISSTRING( x ) .AND. ! Empty( x )
         RETURN AllTrim( x )
      ENDIF
   ENDIF

   RETURN cDefaut

/* ==========================================================================
 *  EMPLACEMENT DES FICHIERS
 *  - fichiers de donnees (debiteurs, etats) : [GENERAL] DOSSIER_DONNEES (mode 11bis : C:\Dbase),
 *    sinon dossier du programme (mode SC : C:\Deparcom) ;
 *  - fichiers du programme (parametres, suivi, alertes, journal, .etat, .stop) : sous-dossier
 *    Creditsafe du dossier du programme (ex. C:\Deparcom\Creditsafe), cree automatiquement,
 *    ou [GENERAL] DOSSIER_TRAVAIL ;
 *  - un nom de fichier avec un chemin complet est utilise tel quel.
 * ========================================================================== */
#define SOUS_DOSSIER  "Creditsafe"

STATIC FUNCTION DossierProgramme()
   RETURN hb_DirSepAdd( hb_FNameDir( hb_ProgName() ) )

STATIC FUNCTION EstCheminComplet( cFic )
   RETURN Left( cFic, 1 ) == "\" .OR. Left( cFic, 1 ) == "/" .OR. ":" $ cFic

/* cFic place dans cDossier s'il n'a pas de chemin complet */
STATIC FUNCTION DansDossier( cDossier, cFic )

   IF Empty( cDossier ) .OR. EstCheminComplet( cFic )
      RETURN cFic
   ENDIF

   RETURN hb_DirSepAdd( cDossier ) + cFic

/* Dossier des donnees : DOSSIER_DONNEES (relatif = au dossier du programme), sinon dossier du programme */
STATIC FUNCTION DossierDonnees()
   RETURN DansDossier( DossierProgramme(), Cfg( "GENERAL", "DOSSIER_DONNEES", "" ) )

/* Dossier de travail : DOSSIER_TRAVAIL (relatif = au dossier du programme), sinon dossier du .ini */
STATIC FUNCTION DossierTravail()

   LOCAL c := Cfg( "GENERAL", "DOSSIER_TRAVAIL", "" )

   IF Empty( c )
      RETURN hb_FNameDir( s_cIniFile )
   ENDIF

   RETURN DansDossier( DossierProgramme(), c )

STATIC FUNCTION CheminDonnees( cFic )
   RETURN DansDossier( DossierDonnees(), cFic )

STATIC FUNCTION CheminTravail( cFic )
   RETURN DansDossier( DossierTravail(), cFic )

/* Chemin absolu en majuscules (pour comparer deux emplacements) */
STATIC FUNCTION CheminAbsolu( cFic )

   IF ! EstCheminComplet( cFic )
      cFic := hb_DirSepAdd( hb_cwd() ) + cFic
   ENDIF

   RETURN Upper( StrTran( cFic, "/", "\" ) )

/* Deplace un fichier (renommage, sinon copie puis effacement : autre disque). .T. si reussi */
STATIC FUNCTION DeplaceFichier( cDe, cVers )

   IF FRename( cDe, cVers ) == 0
      RETURN .T.
   ENDIF
   IF hb_vfCopyFile( cDe, cVers ) == 0
      IF FErase( cDe ) == 0
         RETURN .T.
      ENDIF
      FErase( cVers )
   ENDIF

   RETURN .F.

/* Fichier de parametres par defaut : ancienne place (a cote du programme) -> sous-dossier Creditsafe.
   Renvoie un message (vide si rien a faire) ; cErr si le deplacement echoue. */
STATIC FUNCTION MigreIni( cIni, cErr )

   LOCAL cAncien := DossierProgramme() + hb_FNameNameExt( cIni ), cMsg := ""

   cErr := ""
   IF ! hb_DirExists( hb_FNameDir( cIni ) )
      hb_DirBuild( hb_FNameDir( cIni ) )
   ENDIF
   IF ! hb_FileExists( cIni ) .AND. hb_FileExists( cAncien )
      IF DeplaceFichier( cAncien, cIni )
         cMsg := "Fichier deplace : " + cAncien + " -> " + cIni
      ELSE
         cErr := "impossible de deplacer " + cAncien + " vers " + cIni
      ENDIF
   ENDIF

   RETURN cMsg

/* Fichiers de travail encore a l'ancienne place (dossier du programme, ancien [GENERAL] DOSSIER,
   dossier courant) : deplaces dans le dossier de travail. Renvoie les messages ; cErr si echec. */
STATIC FUNCTION MigreFichiersTravail( cErr )

   LOCAL aMsg := {}, aDossiers := {}, aFic := {}, cD, cF, cBase, cExt, cVers, cDe, aVus := {}

   cErr := ""
   IF ! Empty( DossierTravail() ) .AND. ! hb_DirExists( DossierTravail() )
      hb_DirBuild( DossierTravail() )
      IF ! hb_DirExists( DossierTravail() )
         cErr := "impossible de creer le dossier " + DossierTravail()
         RETURN aMsg
      ENDIF
      AAdd( aMsg, "Dossier cree : " + DossierTravail() )
   ENDIF
   FOR EACH cD IN { DossierProgramme(), DossierDonnees(), Cfg( "GENERAL", "DOSSIER", "" ), hb_cwd() }
      IF ! Empty( cD ) .AND. ! CheminAbsolu( hb_DirSepAdd( cD ) ) == CheminAbsolu( hb_DirSepAdd( iif( Empty( DossierTravail() ), hb_cwd(), DossierTravail() ) ) ) .AND. ;
         AScan( aDossiers, {| x | CheminAbsolu( hb_DirSepAdd( x ) ) == CheminAbsolu( hb_DirSepAdd( cD ) ) } ) == 0
         AAdd( aDossiers, cD )
      ENDIF
   NEXT
   /* suivi et alertes (avec index, memo et ancienne version _av), journal, etat */
   FOR EACH cF IN { Cfg( "GENERAL", "FICHIER_SUIVI", "CsSuivi.dbf" ), Cfg( "GENERAL", "FICHIER_ALERTES", "CsAlertes.dbf" ) }
      IF ! EstCheminComplet( cF )
         cBase := hb_FNameName( cF )
         FOR EACH cExt IN { hb_FNameExt( cF ), ".cdx", ".fpt" }
            AAdd( aFic, cBase + cExt )
            AAdd( aFic, cBase + "_av" + cExt )
         NEXT
      ENDIF
   NEXT
   FOR EACH cF IN { Cfg( "GENERAL", "FICHIER_LOG", "creditsafe.log" ), hb_FNameName( s_cIniFile ) + ".etat" }
      IF ! EstCheminComplet( cF )
         AAdd( aFic, cF )
      ENDIF
   NEXT
   FOR EACH cF IN aFic
      cVers := CheminTravail( cF )
      FOR EACH cD IN aDossiers
         cDe := hb_DirSepAdd( cD ) + cF
         IF hb_FileExists( cDe ) .AND. AScan( aVus, Upper( cF ) ) == 0
            AAdd( aVus, Upper( cF ) )
            IF hb_FileExists( cVers )
               AAdd( aMsg, "ATTENTION : " + cDe + " ignore, " + cVers + " existe deja" )
            ELSEIF DeplaceFichier( cDe, cVers )
               AAdd( aMsg, "Fichier deplace : " + cDe + " -> " + cVers )
            ELSE
               cErr := "impossible de deplacer " + cDe + " vers " + cVers + " (fichier ouvert ?)"
               RETURN aMsg
            ENDIF
         ENDIF
      NEXT
   NEXT

   RETURN aMsg

/* ==========================================================================
 *  INTERRUPTION
 *  - touche Echap dans la fenetre du programme
 *  - ou creation du fichier [GENERAL] FICHIER_ARRET (creditsafe.stop), utile en tache planifiee
 *  Le traitement en cours (debiteur ou page d'alertes) est termine, puis le programme
 *  s'arrete normalement : fichiers fermes, bilan ecrit dans le log.
 * ========================================================================== */
STATIC FUNCTION FichierArret()
   RETURN CheminTravail( Cfg( "GENERAL", "FICHIER_ARRET", "creditsafe.stop" ) )

/* Au demarrage : supprime un fichier d'arret oublie et vide le tampon clavier */
STATIC PROCEDURE PrepareArret()

   LOCAL cFic := FichierArret()

   IF hb_FileExists( cFic )
      FErase( cFic )
      CsLog( "Ancien fichier d'arret supprime : " + cFic )
   ENDIF
   CLEAR TYPEAHEAD
   CsLog( "Pour interrompre : touche Echap, ou creer le fichier " + cFic )

   RETURN

STATIC FUNCTION DemandeArret()

   LOCAL nTouche, cFic := FichierArret(), nLus := 0

   /* au plus 50 evenements par appel : sans clavier (entree redirigee), certains terminaux
      renvoient sans fin le meme evenement. Evenements de fenetre (croix) : en mode menu seulement */
   DO WHILE ++nLus <= 50 .AND. ;
      ( nTouche := Inkey( , INKEY_KEYBOARD + INKEY_LDOWN + iif( s_lMenu, HB_INKEY_GTEVENT, 0 ) ) ) != 0
      IF nTouche == HB_K_CLOSE
         s_lFermer := .T.
         CsLog( "*** Interruption demandee (fermeture de la fenetre) ***" )
         RETURN .T.
      ENDIF
      IF nTouche == K_ESC
         CsLog( "*** Interruption demandee (touche Echap) ***" )
         RETURN .T.
      ENDIF
      IF nTouche == K_LBUTTONDOWN .AND. s_lMenu .AND. MRow() == LIG_BOUTONS .AND. MCol() >= 2 .AND. MCol() <= 10
         CsLog( "*** Interruption demandee (bouton Arreter) ***" )
         RETURN .T.
      ENDIF
   ENDDO
   IF hb_FileExists( cFic )
      FErase( cFic )
      CsLog( "*** Interruption demandee (fichier " + cFic + ") ***" )
      RETURN .T.
   ENDIF

   RETURN .F.

/* ==========================================================================
 *  SERIES DE DEBITEURS (3 premiers caracteres du CA)
 * ========================================================================== */

/* "ABC,DEF" -> { "ABC", "DEF" } (majuscules, sans doublon, triees). Vide, TOUT ou * -> {} (tout le fichier).
   lValides passe a .F. si une serie n'a pas exactement LongSerie() lettres ou chiffres (3 en 11bis, 4 en SC). */
STATIC FUNCTION ListeSeries( cListe, lValides )

   LOCAL aRes := {}, c, i

   lValides := .T.
   IF ! HB_ISSTRING( cListe )
      RETURN {}
   ENDIF
   cListe := Upper( AllTrim( cListe ) )
   IF Empty( cListe ) .OR. cListe == "TOUT" .OR. cListe == "*"
      RETURN {}
   ENDIF
   FOR EACH c IN hb_ATokens( StrTran( StrTran( cListe, ";", "," ), " ", "," ), "," )
      IF Empty( c )
         LOOP
      ENDIF
      IF Len( c ) != LongSerie()
         lValides := .F.
      ENDIF
      FOR i := 1 TO Len( c )
         IF ! IsDigit( SubStr( c, i, 1 ) ) .AND. ! ( SubStr( c, i, 1 ) >= "A" .AND. SubStr( c, i, 1 ) <= "Z" )
            lValides := .F.
         ENDIF
      NEXT
      IF AScan( aRes, {| x | x == c } ) == 0
         AAdd( aRes, c )
      ENDIF
   NEXT
   ASort( aRes )

   RETURN aRes

STATIC FUNCTION ChaineSeries( aSeries )

   LOCAL c := ""

   AEval( aSeries, {| x | c += iif( Empty( c ), "", "," ) + x } )

   RETURN c

/* ==========================================================================
 *  MODES D'UTILISATION : 11bis (creditsafe.ini, DebSiren.dbf) et SC (SCcreditsafe.ini, Scdeb1.dbf)
 *  Chaque mode a son fichier de parametres, et donc ses fichiers de suivi, d'alertes, de journal,
 *  de dernieres series (.etat) et d'arret.
 * ========================================================================== */
STATIC FUNCTION EstNomMode( c )
   RETURN HB_ISSTRING( c ) .AND. ( Upper( AllTrim( c ) ) == "SC" .OR. Upper( AllTrim( c ) ) == "11BIS" )

/* Fichier de parametres d'un mode : SC<programme>.ini pour SC, <programme>.ini sinon (11bis) */
STATIC FUNCTION IniDuMode( cNomMode )

   LOCAL cDir := DossierProgramme() + SOUS_DOSSIER + hb_ps()

   IF Upper( ToS( cNomMode ) ) == "SC"
      RETURN cDir + "SC" + hb_FNameName( hb_ProgName() ) + ".ini"
   ENDIF

   RETURN cDir + hb_FNameName( hb_ProgName() ) + ".ini"

STATIC FUNCTION NomMode()
   RETURN Cfg( "GENERAL", "NOM_MODE", "11bis" )

/* Champ, longueur et tag des series ; longueur du groupe (portefeuille) */
STATIC FUNCTION ChampSerie()
   RETURN Cfg( "SELECTION", "CHAMP_SERIE", Cfg( "CHAMPS", "CA", "CA" ) )

STATIC FUNCTION LongSerie()
   RETURN Max( 1, Min( 20, Val( Cfg( "SELECTION", "LONGUEUR_SERIE", "3" ) ) ) )

STATIC FUNCTION TagSerieCfg()
   RETURN Cfg( "SELECTION", "TAG_SERIE", Cfg( "SELECTION", "TAG_CA", "" ) )

STATIC FUNCTION LongGroupe()
   RETURN Max( 1, Min( 20, Val( Cfg( "PORTEFEUILLE", "LONGUEUR_GROUPE", "2" ) ) ) )

/* Largeur d'une colonne d'apres les valeurs de la liste, entre nMin et nMax */
STATIC FUNCTION LargeurChamp( aListe, cChamp, nMin, nMax )

   LOCAL n := nMin

   AEval( aListe, {| h | n := Max( n, Len( AllTrim( ToS( hb_HGetDef( h, cChamp, "" ) ) ) ) ) } )

   RETURN Min( nMax, n )

/* Largeur de la colonne de l'identifiant : libelle et valeurs de la liste (7 a 12 caracteres) */
STATIC FUNCTION LargeurCA( aListe )

   LOCAL n := Max( 7, Len( LibCA() ) )

   AEval( aListe, {| h | n := Max( n, Len( ToS( h[ "CA" ] ) ) ) } )

   RETURN Min( 12, n )

/* Valeur du groupe (portefeuille) : un champ date donne le mois (AAAA-MM), sinon le texte du champ */
/* Groupe (portefeuille) d'une fiche : [PORTEFEUILLE] CHAMP_GROUPE (en mode SC : champ DATE -> un
   portefeuille par mois, AAAA-MM), sinon debut du CA, sinon de CODERELA, sinon groupe par defaut */
STATIC FUNCTION GroupeFiche( nPosGroupe, cCA, cRela, cSerieDef, nLongGroupe )

   LOCAL cSerie

   DO CASE
   CASE nPosGroupe > 0
      cSerie := ValeurGroupe( DEB->( FieldGet( nPosGroupe ) ) )
      cSerie := Upper( PadR( iif( Empty( cSerie ), cSerieDef, cSerie ), nLongGroupe ) )
   CASE ! Empty( cCA )
      cSerie := Upper( PadR( cCA, nLongGroupe ) )
   CASE ! Empty( cRela )
      cSerie := Upper( PadR( cRela, nLongGroupe ) )
   OTHERWISE
      cSerie := Upper( PadR( cSerieDef, nLongGroupe ) )
   ENDCASE

   RETURN cSerie

/* SIREN (ou SIRET) tel que lu dans le fichier des debiteurs, en texte */
STATIC FUNCTION SirenTexte( xSiren )
   RETURN iif( HB_ISNUMERIC( xSiren ), iif( xSiren == 0, "", iif( xSiren < 1000000000, StrZero( xSiren, 9 ), StrZero( xSiren, 14 ) ) ), AllTrim( ToS( xSiren ) ) )

/* Cle de rapprochement d'un debiteur sans SIREN : nom + CP + ville (une correction d'adresse relance la recherche) */
STATIC FUNCTION CleNom( cNom, cCP, cVille )
   RETURN "N:" + Left( hb_MD5( Upper( cNom ) + "|" + Chiffres( cCP ) + "|" + Upper( cVille ) ), 18 )

STATIC FUNCTION ValeurGroupe( xVal )

   IF HB_ISDATE( xVal )
      RETURN iif( Empty( xVal ), "", Left( DToS( xVal ), 4 ) + "-" + SubStr( DToS( xVal ), 5, 2 ) )
   ENDIF

   RETURN AllTrim( ToS( xVal ) )

/* Libelle de l'identifiant du debiteur dans les ecrans (CA en 11bis, Dossier en SC) */
STATIC FUNCTION LibCA()
   RETURN Cfg( "CHAMPS", "LIBELLE_CA", Cfg( "CHAMPS", "CA", "CA" ) )

STATIC FUNCTION TitreFenetre()
   RETURN "Creditsafe - surveillance des debiteurs - mode " + NomMode()

/* Menu : passe dans l'autre mode (recharge les parametres, le journal et les dernieres series) */
STATIC PROCEDURE ChangeMode()

   LOCAL cCible := iif( Upper( NomMode() ) == "SC", "11bis", "SC" ), cIni := IniDuMode( cCible ), cAncien := s_cIniFile
   LOCAL lExiste, cMsgIni, cErr := "", aMsg

   IF ! Confirme( "Passer en mode " + cCible + " (" + cIni + ") ?" )
      RETURN
   ENDIF
   cMsgIni := MigreIni( cIni, @cErr )
   IF ! Empty( cErr )
      Attente( "ERREUR : " + cErr, "OK" )
      RETURN
   ENDIF
   lExiste := hb_FileExists( cIni )
   IF ! ChargeConfig( cIni, cCible == "SC" )
      Attente( iif( lExiste, "Fichier de parametres illisible : " + cIni, ;
                    "Fichier de parametres cree : " + cIni + " - completez-le (identifiants Creditsafe) puis changez de mode." ), "OK" )
      ChargeConfig( cAncien )
      RETURN
   ENDIF
   s_hSession      := NIL
   s_cMarqueSeries := ""
   s_lSeriesArg    := .F.
   AppliqueConfig()
   IF s_nLog != -1
      FClose( s_nLog )
   ENDIF
   aMsg := MigreFichiersTravail( @cErr )
   OuvreLog()
   IF ! Empty( cMsgIni )
      CsLog( cMsgIni, .F. )
   ENDIF
   AEval( aMsg, {| m | CsLog( m, .F. ) } )
   IF ! Empty( cErr )
      CsLog( "ERREUR : " + cErr, .F. )
      Attente( "ERREUR : " + cErr, "OK" )
   ENDIF
   CsLog( "Mode " + NomMode() + " : parametres " + s_cIniFile, .F. )
   RepriseEtat()
   hb_gtInfo( HB_GTI_WINTITLE, TitreFenetre() )

   RETURN

/* Argument de la ligne de commande qui designe des series et pas un fichier .ini :
   sans point ni chemin (la validite des series est controlee ensuite) */
STATIC FUNCTION EstListeSeries( c )
   RETURN HB_ISSTRING( c ) .AND. ! Empty( c ) .AND. ! "." $ c .AND. ! "\" $ c .AND. ! "/" $ c .AND. ! ":" $ c

/* Tag d'index de l'alias courant dont la cle est le champ cChCA (ou UPPER(champ), ou champ+...) :
   cTag s'il est renseigne, sinon recherche automatique. "" si aucun. Sans message. */
STATIC FUNCTION TagChamp( cChCA, cTag )

   LOCAL i, cCle

   cChCA := Upper( cChCA )
   cTag  := ToS( cTag )
   IF ! Empty( cTag )
      RETURN iif( ordNumber( cTag ) > 0 .AND. CleCA( ordKey( cTag ), cChCA ), cTag, "" )
   ENDIF
   FOR i := 1 TO ordCount()
      cCle := ordKey( i )
      IF CleCA( cCle, cChCA )
         RETURN ordName( i )
      ENDIF
   NEXT

   RETURN ""

/* .T. si la cle d'index commence par le champ CA (une recherche sur le debut du CA est alors possible) */
STATIC FUNCTION CleCA( cCle, cChCA )

   cCle := Upper( StrTran( ToS( cCle ), " ", "" ) )

   RETURN cCle == cChCA .OR. cCle == "UPPER(" + cChCA + ")" .OR. Left( cCle, Len( cChCA ) + 1 ) == cChCA + "+"

/* Journal : debut de lecture d'une serie (apres dbSeek) */
/* Compte une fiche lue ou ecartee, au total et pour la serie en cours */
STATIC PROCEDURE Ecart( hCpt, hCptSerie, cMotif )

   hCpt[ cMotif ]      := hb_HGetDef( hCpt, cMotif, 0 ) + 1
   hCptSerie[ cMotif ] := hb_HGetDef( hCptSerie, cMotif, 0 ) + 1

   RETURN

/* Journal : fiches lues et ecartees, avec le motif */
STATIC PROCEDURE LigneCompteurs( hCpt, cFiltre )

   LOCAL aMotifs := { ;
      { "LUES",                       "Fiches lues" }, ;
      { "FILTRE",                     "Ecartees par le filtre (" + cFiltre + ")" }, ;
      { "SANS_SIREN_SANS_NOM",        "Ecartees : sans SIREN et sans nom" }, ;
      { "SANS_SIREN_SANS_CP_VILLE",   "Ecartees : sans SIREN, ni code postal ni ville" }, ;
      { "SANS_SIREN_PAR_NOM_INACTIF", "Ecartees : sans SIREN (recherche par nom desactivee)" }, ;
      { "DEJA_TRAITE",                "Ecartees : deja traitees (ou en double)" }, ;
      { "ETAT_EXCLU",                 "Ecartees : dossier en etat " + Cfg( "RETRAIT", "VALEURS", "S,Y,Z" ) + " (surveillance inutile)" } }
   LOCAL a

   FOR EACH a IN aMotifs
      IF a:__enumIndex() == 1 .OR. hb_HGetDef( hCpt, a[ 1 ], 0 ) > 0
         CsLog( "   " + PadR( a[ 2 ], 60 ) + Str( hb_HGetDef( hCpt, a[ 1 ], 0 ), 7 ) )
      ENDIF
   NEXT

   RETURN

/* Journal : resume d'une serie terminee */
STATIC PROCEDURE FinSerie( cSerie, hCptSerie )

   LOCAL nLues := hb_HGetDef( hCptSerie, "LUES", 0 ), nEcart := 0, k

   FOR EACH k IN hb_HKeys( hCptSerie )
      IF ! k == "LUES"
         nEcart += hCptSerie[ k ]
      ENDIF
   NEXT
   IF nLues > 0
      CsLog( "--- Serie " + cSerie + " : " + hb_ntos( nLues ) + " fiche(s) lue(s), " + hb_ntos( nEcart ) + " ecartee(s)" + ;
             iif( hb_HGetDef( hCptSerie, "FILTRE", 0 ) > 0, ", dont " + hb_ntos( hCptSerie[ "FILTRE" ] ) + " par le filtre", "" ) )
   ENDIF

   RETURN

STATIC PROCEDURE DebutSerie( cSerie, nPosCA )

   CsLog( "--- Serie " + cSerie + ;
          iif( ! DEB->( Eof() ) .AND. Left( DEB->( FieldGet( nPosCA ) ), Len( cSerie ) ) == cSerie, "", ;
               " : aucun debiteur dans le fichier" ) )

   RETURN

/* Positions des champs "ADR1+ADR2" (ou "ADR1,ADR2") dans l'alias DEB */
/* Comme PosChamps, sans message pour les champs absents */
STATIC FUNCTION PosChampsMuet( cListe )

   LOCAL aPos := {}, cCh

   FOR EACH cCh IN hb_ATokens( StrTran( cListe, ",", "+" ), "+" )
      cCh := AllTrim( cCh )
      IF ! Empty( cCh ) .AND. DEB->( FieldPos( cCh ) ) > 0
         AAdd( aPos, DEB->( FieldPos( cCh ) ) )
      ENDIF
   NEXT

   RETURN aPos

STATIC FUNCTION PosChamps( cListe, cFic )

   LOCAL aPos := {}, cCh, nPos

   FOR EACH cCh IN hb_ATokens( StrTran( cListe, ",", "+" ), "+" )
      cCh := AllTrim( cCh )
      IF ! Empty( cCh )
         nPos := DEB->( FieldPos( cCh ) )
         IF nPos > 0
            AAdd( aPos, nPos )
         ELSE
            CsLog( "ATTENTION : champ " + cCh + " absent de " + cFic + " (voir [CHAMPS])" )
         ENDIF
      ENDIF
   NEXT

   RETURN aPos

/* Valeurs des champs (positions) du debiteur courant, separees par un espace */
STATIC FUNCTION ValeurChamps( aPos )

   LOCAL cRes := "", nPos, c

   FOR EACH nPos IN aPos
      c := AllTrim( ToS( DEB->( FieldGet( nPos ) ) ) )
      IF ! Empty( c )
         cRes += iif( Empty( cRes ), "", " " ) + c
      ENDIF
   NEXT

   RETURN cRes

/* Valeur du premier champ non vide parmi les positions donnees */
STATIC FUNCTION PremierChamp( aPos )

   LOCAL nPos, c

   FOR EACH nPos IN aPos
      c := AllTrim( ToS( DEB->( FieldGet( nPos ) ) ) )
      IF ! Empty( c )
         RETURN c
      ENDIF
   NEXT

   RETURN ""

STATIC FUNCTION NormaliseSiren( c )

   c := Chiffres( c )
   DO CASE
   CASE Len( c ) == 14            /* SIRET -> SIREN */
      RETURN Left( c, 9 )
   CASE Len( c ) == 9
      RETURN c
   CASE Len( c ) == 8             /* zero de tete perdu */
      RETURN "0" + c
   ENDCASE

   RETURN ""

/* Cle de Luhn du SIREN */
STATIC FUNCTION SirenValide( c )

   LOCAL i, n, nSomme := 0

   IF Len( c ) != 9 .OR. c == "000000000"
      RETURN .F.
   ENDIF
   FOR i := 1 TO 9
      n := Val( SubStr( c, i, 1 ) )
      IF i % 2 == 0
         n *= 2
         IF n > 9
            n -= 9
         ENDIF
      ENDIF
      nSomme += n
   NEXT

   RETURN nSomme % 10 == 0

STATIC FUNCTION Chiffres( c )

   LOCAL cRes := "", ch

   FOR EACH ch IN c
      IF ch >= "0" .AND. ch <= "9"
         cRes += ch
      ENDIF
   NEXT

   RETURN cRes

STATIC FUNCTION ToS( x )

   DO CASE
   CASE HB_ISSTRING( x )
      RETURN x
   CASE HB_ISNUMERIC( x )
      RETURN hb_ntos( x )
   CASE HB_ISLOGICAL( x )
      RETURN iif( x, "true", "false" )
   CASE HB_ISDATE( x )
      RETURN DToC( x )
   CASE HB_ISHASH( x ) .OR. HB_ISARRAY( x )
      RETURN hb_jsonEncode( x )
   ENDCASE

   RETURN ""

STATIC FUNCTION PremierNonVide( aVal )

   LOCAL x

   FOR EACH x IN aVal
      IF ! Empty( ToS( x ) )
         RETURN ToS( x )
      ENDIF
   NEXT

   RETURN ""

STATIC PROCEDURE Compte( hStat, cCle )

   hStat[ cCle ] := hb_HGetDef( hStat, cCle, 0 ) + 1

   RETURN

STATIC PROCEDURE OuvreLog()

   LOCAL cFic := CheminTravail( Cfg( "GENERAL", "FICHIER_LOG", "creditsafe.log" ) )

   IF ! hb_FileExists( cFic )
      FClose( FCreate( cFic ) )
   ENDIF
   /* ouvert en partage : le journal reste lisible (Bloc-notes) pendant que le programme tourne */
   s_nLog := FOpen( cFic, FO_READWRITE + FO_SHARED )
   IF s_nLog != -1
      FSeek( s_nLog, 0, FS_END )
   ENDIF

   RETURN

/* Mode menu : le journal defile dans le haut de l'ecran (lignes 0 a LIG_LOG_FIN),
   le bas reste libre pour le bouton Arreter */
STATIC PROCEDURE LogEcran( cLigne )

   LOCAL nLarg := MaxCol() + 1

   DO WHILE .T.
      Scroll( 0, 0, LIG_LOG_FIN, MaxCol(), 1 )
      @ LIG_LOG_FIN, 0 SAY Left( cLigne, nLarg )
      cLigne := SubStr( cLigne, nLarg + 1 )
      IF Empty( cLigne )
         EXIT
      ENDIF
   ENDDO

   RETURN

/* lEcran = .F. : journal seulement (action du menu dont l'ecran ne doit pas defiler) */
STATIC PROCEDURE CsLog( cMsg, lEcran )

   LOCAL cLigne := DToC( Date() ) + " " + Time() + "  " + cMsg

   hb_default( @lEcran, .T. )
   IF ! lEcran
      /* rien a l'ecran */
   ELSEIF s_lMenu
      LogEcran( cLigne )
   ELSE
      OutStd( cLigne + hb_eol() )
   ENDIF
   IF s_nLog != -1
      FWrite( s_nLog, cLigne + CRLF )
   ENDIF

   RETURN

/* Fichier de parametres par defaut (cree s'il est absent) : mode 11bis, ou mode SC si lSC */
STATIC FUNCTION IniParDefaut( lSC )

   hb_default( @lSC, .F. )

   RETURN ;
      "; Parametres de creditsafe.exe - mode " + iif( lSC, "SC", "11bis" ) + CRLF + ;
      "[GENERAL]" + CRLF + ;
      "NOM_MODE=" + iif( lSC, "SC", "11bis" ) + CRLF + ;
      "DOSSIER_DONNEES=" + iif( lSC, "", "C:\Dbase" ) + CRLF + ;
      "DOSSIER_TRAVAIL=" + CRLF + ;
      "FICHIER_DEBITEURS=" + iif( lSC, "Scdeb1.dbf", "DebSiren.dbf" ) + CRLF + ;
      "FICHIER_SUIVI=" + iif( lSC, "SCSuivi.dbf", "CsSuivi.dbf" ) + CRLF + ;
      "FICHIER_ALERTES=" + iif( lSC, "SCAlertes.dbf", "CsAlertes.dbf" ) + CRLF + ;
      "FICHIER_LOG=" + iif( lSC, "SCcreditsafe.log", "creditsafe.log" ) + CRLF + ;
      "FICHIER_ARRET=" + iif( lSC, "SCcreditsafe.stop", "creditsafe.stop" ) + CRLF + ;
      "CODEPAGE=FRWIN" + CRLF + ;
      "CODEPAGE_DBF=FR850" + CRLF + ;
      "SIMULATION=1" + CRLF + ;
      "MAX_DEBITEURS=0" + CRLF + CRLF + ;
      "[CHAMPS]" + CRLF + ;
      "SIREN=SIREN" + CRLF + ;
      "CA=" + iif( lSC, "NUMERODOSS", "CA" ) + CRLF + ;
      "LIBELLE_CA=" + iif( lSC, "Dossier", "CA" ) + CRLF + ;
      "CODERELA=CODERELA" + CRLF + ;
      "NOM=RS|NOM" + CRLF + ;
      "ADRESSE=ADR1+ADR2" + CRLF + ;
      "CP=CP" + CRLF + ;
      "VILLE=VILLE" + CRLF + ;
      "LIMITE=" + CRLF + ;
      "FILTRE=" + iif( lSC, "SD>0", 'AllTrim(TYPDEB)=="PROF"' ) + CRLF + ;
      "CONTROLE_LUHN=1" + CRLF + CRLF + ;
      "[SELECTION]" + CRLF + ;
      "SERIES=" + CRLF + ;
      "CHAMP_SERIE=" + iif( lSC, "CODERELA", "CA" ) + CRLF + ;
      "LONGUEUR_SERIE=" + iif( lSC, "4", "3" ) + CRLF + ;
      "TAG_SERIE=" + iif( lSC, "CODERELA", "CA" ) + CRLF + ;
      "TAG_CA=" + iif( lSC, "", "CA" ) + CRLF + CRLF + ;
      "[RECHERCHE]" + CRLF + ;
      "PAR_NOM=1" + CRLF + ;
      "NOM_SEUL=0" + CRLF + ;
      "SCORE_AUTO=80" + CRLF + ;
      "SCORE_MIN=55" + CRLF + ;
      "ECART_MIN=10" + CRLF + ;
      "NB_CANDIDATS=20" + CRLF + CRLF + ;
      "[API]" + CRLF + ;
      "ENVIRONNEMENT=SANDBOX" + CRLF + ;
      "URL_LIVE=https://connect.creditsafe.com/v1" + CRLF + ;
      "URL_SANDBOX=https://connect.sandbox.creditsafe.com/v1" + CRLF + ;
      "UTILISATEUR=" + CRLF + ;
      "MOT_DE_PASSE=" + CRLF + ;
      "PAUSE_MS=250" + CRLF + ;
      "TIMEOUT_S=60" + CRLF + CRLF + ;
      "[PORTEFEUILLE]" + CRLF + ;
      "PREFIXE_NOM=" + iif( lSC, "SC-DEB-", "DEB-" ) + CRLF + ;
      "CHAMP_GROUPE=" + iif( lSC, "DATE", "" ) + CRLF + ;
      "LONGUEUR_GROUPE=" + iif( lSC, "7", "2" ) + CRLF + ;
      "SERIE_PAR_DEFAUT=" + iif( lSC, "0000-00", "ZZ" ) + CRLF + ;
      "LIMITE_PERSONNELLE=" + CRLF + ;
      "EMAILS=" + CRLF + ;
      "PORTEFEUILLE_MODELE_REGLES=" + CRLF + ;
      "PAYS_REGLES=FR" + CRLF + CRLF + ;
      "[RETRAIT]" + CRLF + ;
      "FICHIER_ETATS=" + iif( lSC, "SCDEB2.DBF", "" ) + CRLF + ;
      "CHAMP_CLE=NUMERODOSS" + CRLF + ;
      "CHAMP_ETAT=ETAT" + CRLF + ;
      "VALEURS=S,Y,Z" + CRLF + ;
      "CHAMP_MAJ=UPDATED_AT" + CRLF + ;
      "TAG_MAJ=" + CRLF + ;
      "EXCLURE_SURVEIL=1" + CRLF + ;
      "CHAMP_DATE_SURVEIL=" + iif( lSC, "AUDIENCE", "" ) + CRLF + CRLF + ;
      "[ALERTES]" + CRLF + ;
      "JOURS=30" + CRLF + ;
      "SEULEMENT_NON_TRAITEES=1" + CRLF + ;
      "MARQUER_TRAITEES=0" + CRLF

/* ==========================================================================
 *  FENETRE WINDOWS (GTWVT) POUR LE MENU
 *  Vraie fenetre Windows : souris, police et taille reglables, croix de fermeture.
 *  Les lancements SURVEIL / ALERTES / TEST (taches planifiees) restent en console.
 *  Si GTWVT n'est pas disponible, le menu reste dans la console.
 * ========================================================================== */
STATIC PROCEDURE OuvreFenetre()

   LOCAL pGT := hb_gtCreate( "WVT" ), nHaut

   IF Empty( pGT )
      RETURN
   ENDIF
   s_pFenetre := pGT
   hb_gtSelect( pGT )
   /* 43 lignes x 132 colonnes. Police de 18 pixels au plus, reduite si l'ecran est trop petit
      (marge de 90 pixels pour la barre de titre et la barre des taches) */
   nHaut := hb_gtInfo( HB_GTI_DESKTOPHEIGHT )
   nHaut := iif( HB_ISNUMERIC( nHaut ) .AND. nHaut > 0, Min( 18, Int( ( nHaut - 90 ) / 43 ) ), 18 )
   nHaut := Max( 12, nHaut - nHaut % 2 )
   hb_gtInfo( HB_GTI_FONTNAME, "Consolas" )
   hb_gtInfo( HB_GTI_FONTSIZE, nHaut )
   hb_gtInfo( HB_GTI_FONTWIDTH, nHaut / 2 )
   SetMode( 43, 132 )
   hb_gtInfo( HB_GTI_WINTITLE, TitreFenetre() )
   hb_gtInfo( HB_GTI_RESIZABLE, .T. )      /* agrandir la fenetre agrandit les caracteres */
   hb_gtInfo( HB_GTI_CLOSEMODE, 1 )        /* la croix envoie HB_K_CLOSE : arret propre */
   /* double-clic sur l'exe : la console vide ouverte par Windows est fermee */
   CS_LIBERECONSOLE()

   RETURN

#pragma BEGINDUMP

#include "hbapi.h"

#if defined( HB_OS_WIN )
   #include <windows.h>
#endif

/* Ferme la console si elle n'appartient qu'a ce programme (lancement par double-clic).
   Lance depuis une invite de commandes, la console est partagee : on la laisse. */
HB_FUNC_STATIC( CS_LIBERECONSOLE )
{
#if defined( HB_OS_WIN )
   /* fonctions chargees dynamiquement : pas de dependance a la version des en-tetes Windows */
   typedef DWORD ( WINAPI * PGETCONSOLEPROCESSLIST )( LPDWORD, DWORD );
   typedef HWND ( WINAPI * PGETCONSOLEWINDOW )( void );
   HMODULE hK32 = GetModuleHandle( TEXT( "kernel32.dll" ) );
   PGETCONSOLEPROCESSLIST pList = hK32 ? ( PGETCONSOLEPROCESSLIST ) ( void * ) GetProcAddress( hK32, "GetConsoleProcessList" ) : NULL;
   PGETCONSOLEWINDOW pWnd = hK32 ? ( PGETCONSOLEWINDOW ) ( void * ) GetProcAddress( hK32, "GetConsoleWindow" ) : NULL;
   DWORD adw[ 4 ];

   if( pList && pWnd && pWnd() != NULL && pList( adw, 4 ) == 1 )
   {
      hb_retl( FreeConsole() != 0 );
      return;
   }
#endif
   hb_retl( HB_FALSE );
}

#pragma ENDDUMP
