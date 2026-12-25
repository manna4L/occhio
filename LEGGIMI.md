# Occhio

App per iPhone che collega i Ray-Ban Meta a Claude: fai una domanda a voce, gli
occhiali scattano una foto, Claude risponde e senti la risposta negli occhiali.

**Stato: prima versione, mai compilata né provata su occhiali veri.**

## 1. Controllare che si compili (gratis)

1. Crea un account su github.com e un nuovo repository.
2. Carica **il contenuto** di questa cartella, compresa la cartella `.github`.
3. Apri la scheda **Actions** e guarda il risultato di "Compila".

Il codice non contiene chiavi. Non aggiungerne mai: la chiave API si inserisce
solo nell'app, sull'iPhone. Con un repository pubblico i Mac di GitHub sono
gratuiti, ma chiunque può leggere il codice.

## 2. Preparare gli occhiali

1. Nel Wearables Developer Center completa la verifica e indica come account di
   test quello che usi nell'app Meta AI.
2. Nell'app Meta AI: Impostazioni > Informazioni sull'app, tocca 5 volte la
   versione e attiva Developer Mode. Può disattivarsi dopo un aggiornamento.

## 3. Installare sull'iPhone

Serve l'iscrizione all'Apple Developer Program. La firma e l'invio
all'iPhone non sono ancora configurati: si aggiungono quando il passo 1 riesce.

## 4. Primo avvio

1. Inserisci la chiave API di Claude, creata su platform.claude.com.
2. Tocca "Collega gli occhiali" e conferma nell'app Meta AI.
3. Tocca "Chiedi a Claude", aspetta "Dimmi" e fai la domanda.

## 5. "Hey Meta, start Occhio" (sperimentale)

Nel Wearables Developer Center registra l'app con l'identificativo
`app.occhio.assistente` e il nome "Occhio", attiva "Voice Invocation" tra le
funzioni sperimentali e crea una nuova versione su un canale di test.
Meta non indica lingue e Paesi supportati.
