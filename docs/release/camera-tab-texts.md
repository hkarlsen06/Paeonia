# Texts to change when the camera tab ships in 1.2.0

A proposal. Nothing here is live, and the developer has to approve the legal pages. The App Store part has to be ready before the build goes to review, because Apple reads it with the build. The rest changes on the day 1.2.0 goes on sale. `docs/release/checklist.md` has an open item for each.

In 1.2.0 Kamera takes the middle tab. You (Deg) is no longer a tab, but a button under your own picture on Us (Oss). People on 1.0.x and 1.1 still have the You tab.

## The rule

Say "the You page" ("Deg-siden") instead of "the You tab" ("Deg-fanen"). That is true in every version. Say once on each page where it is:

- English: "The You page is under your picture in Us. In versions before 1.2.0 it is a tab of its own."
- Norwegian: "Du finner Deg-siden under bildet ditt i Oss. I versjoner før 1.2.0 er den en egen fane."

Put it after the first mention on the support page, in the privacy policy, in the terms and on the page about deleting an account. Keep the second sentence until nobody uses 1.1 or older.

## Before 1.2.0 goes to review

- `ios/app-store/review-notes.txt`, line 20. Now: "Open the You tab, then Your profile > Sign out." New: "On Us, tap You under your picture, then Your profile > Sign out."
- `ios/app-store/review.json`, line 35. Now: "The You tab shows a support code." New: "The You page, under your picture in Us, shows a support code."
- `ios/app-store/review.json`, line 47. "in You > Notifications" is still right.
- The review notes also need a line about the camera: "The middle tab is a camera. A photo or video goes only to the places you tick under Send to."
- App Store pictures that show the tab bar need new ones, with Kamera in the middle and without You.

## The camera's part of the 1.2.0 App Store texts

Drafts, written on 28 December 2026. The rest of 1.2.0 comes in beside them, and then the whole goes into `ios/Scripts/appstore-metadata-source.json` and `ios/app-store/review.json`.

### What's new

English:

- Added a camera in the middle of the tab bar. Take a photo or a video first, then tick where it goes: Just us, your story, your memories or a question you've both answered. You can tick several.
- Added a camera button you can put on the Lock Screen.
- Improved the camera in chats. The picture freezes as you lift your finger.
- Moved You. It's now a button under your own picture on Us.

Norwegian:

- Lagt til et kamera midt i menyen nederst. Ta bildet eller videoen først, og velg etterpå hvor det skal: Bare oss, storyen din, Minner eller et spørsmål dere begge har svart på. Du kan velge flere.
- Lagt til en kameraknapp du kan ha på låst skjerm.
- Forbedret kameraet i chattene. Bildet fryser idet du løfter fingeren.
- Flyttet Deg. Nå er det en knapp under ditt eget bilde på Oss.

### Description

One new sentence in the section about when only one of you has time, after the one about the drawing. The other sections stay.

- English: "Take a photo and choose where it goes: to your partner to see once, to your story for 24 hours, or to your memories."
- Norwegian: "Ta et bilde og velg hvor det skal: til partneren din som kan se det én gang, til storyen din i 24 timer, eller til minnene deres."

### App Review

For `new` under 1.2.0 in `review.json`:

- "The middle tab is a camera. The person takes or chooses a photo or video first, and then ticks where it goes under Send to: the couple's chat, where it can be seen once, their story for 24 hours, their memories, or a question both have answered. Nothing is ticked beforehand, and nothing is sent until they tap Send."
- "A camera button for the Lock Screen opens the same camera. If App Lock is on, it asks first."
- "You is no longer a tab. It is a button under the person's own picture on Us, with the same content."

For `sinceVideo`: "The middle tab is a camera, and You opens from a button under the person's own picture on Us instead of from a tab."

## On the day 1.2.0 goes on sale

### Website, legal and support pages

#### Norwegian (`legal.no.ts`)

- Line 72
  - Now: Du kan også åpne Deg-fanen i Paeonia, trykke Abonnement og velge Administrer abonnement.
  - New: Du kan også åpne Deg-siden i Paeonia, trykke Abonnement og velge Administrer abonnement.
- Line 80
  - Now: Åpne Deg-fanen, trykk Profilen din, bla ned til Konto, trykk Slett konto og bekreft.
  - New: Åpne Deg-siden, trykk Profilen din, bla ned til Konto, trykk Slett konto og bekreft.
- Line 87
  - Now: Åpne Deg-fanen, trykk Personvern og trygghet og velg Last ned dataene mine for å be om en kopi av det du har lagt inn.
  - New: Åpne Deg-siden, trykk Personvern og trygghet og velg Last ned dataene mine for å be om en kopi av det du har lagt inn.
- Line 95
  - Now: Du slår dem av i Deg-fanen under Varsler.
  - New: Du slår dem av på Deg-siden under Varsler.
- Line 117
  - Now: For å rapportere partneren din åpner du Deg-fanen, trykker Personvern og trygghet og velger raden for å rapportere og forlate forholdet.
  - New: For å rapportere partneren din åpner du Deg-siden, trykker Personvern og trygghet og velger raden for å rapportere og forlate forholdet.
- Line 143
  - Now: Dere kan sjekke tilkoblingen på nytt under Kryptering og enheter i Deg-fanen.
  - New: Dere kan sjekke tilkoblingen på nytt under Kryptering og enheter på Deg-siden.
- Line 154
  - Now: Når du rapporterer et problem fra Deg-fanen, lagrer vi det du skriver, skjermbildene du legger ved, svaret vårt og statusen på rapporten.
  - New: Når du rapporterer et problem fra Deg-siden, lagrer vi det du skriver, skjermbildene du legger ved, svaret vårt og statusen på rapporten.
- Line 162
  - Now: For å stoppe slår du av Del batteriet mitt i Deg-fanen, som sletter den.
  - New: For å stoppe slår du av Del batteriet mitt på Deg-siden, som sletter den.
- Line 189
  - Now: Slår du av Vis når jeg er her i Deg-fanen, ser ingen av dere den andre.
  - New: Slår du av Vis når jeg er her på Deg-siden, ser ingen av dere den andre.
- Line 204
  - Now: Du kan sette delingen på pause når som helst, på kartet i Oss-fanen eller i menyen ved siden av bryteren Del posisjonen min i Deg-fanen, og stoppe den med den bryteren.
  - New: Du kan sette delingen på pause når som helst, på kartet i Oss-fanen eller i menyen ved siden av bryteren Del posisjonen min på Deg-siden, og stoppe den med den bryteren.
- Line 261
  - Now: Slik sletter du kontoen i appen: Åpne Deg-fanen, trykk på Profilen din, bla ned til Konto, trykk Slett konto og bekreft.
  - New: Slik sletter du kontoen i appen: Åpne Deg-siden, trykk på Profilen din, bla ned til Konto, trykk Slett konto og bekreft.
- Line 294
  - Now: For å trekke tilbake samtykket åpner du Deg-fanen, velger Personvern og trygghet og slår av Del bruksstatistikk.
  - New: For å trekke tilbake samtykket åpner du Deg-siden, velger Personvern og trygghet og slår av Del bruksstatistikk.
- Line 295
  - Now: For å få en kopi selv åpner du Deg-fanen, deretter Personvern og trygghet og så Last ned dataene mine.
  - New: For å få en kopi selv åpner du Deg-siden, deretter Personvern og trygghet og så Last ned dataene mine.
- Line 356
  - Now: Du kan administrere eller avslutte et abonnement i Innstillinger, så navnet ditt, så Abonnementer på iPhone, eller i delen Abonnement i Deg-fanen i Paeonia.
  - New: Du kan administrere eller avslutte et abonnement i Innstillinger, så navnet ditt, så Abonnementer på iPhone, eller i delen Abonnement på Deg-siden i Paeonia.
- Line 356
  - Now: Trykk Gjenopprett kjøp på abonnementsskjermen eller i Deg-fanen for å få tilbake et kjøp du allerede har gjort, for eksempel på en ny telefon.
  - New: Trykk Gjenopprett kjøp på abonnementsskjermen eller på Deg-siden for å få tilbake et kjøp du allerede har gjort, for eksempel på en ny telefon.
- Line 378
  - Now: Slik rapporterer du partneren din: Åpne Deg-fanen, så Personvern og trygghet, og trykk Rapporter og forlat forholdet.
  - New: Slik rapporterer du partneren din: Åpne Deg-siden, så Personvern og trygghet, og trykk Rapporter og forlat forholdet.
- Line 392
  - Now: Slik sletter du kontoen: Åpne Deg-fanen i Paeonia, trykk på Profilen din, bla ned til Konto, trykk Slett konto og bekreft.
  - New: Slik sletter du kontoen: Åpne Deg-siden i Paeonia, trykk på Profilen din, bla ned til Konto, trykk Slett konto og bekreft.

#### English (`legal.en.ts`)

- Line 72
  - Now: You can also open the You tab in Paeonia, tap Subscription, then tap Manage subscription.
  - New: You can also open the You page in Paeonia, tap Subscription, then tap Manage subscription.
- Line 74
  - Now: If you paid and Paeonia stays locked, tap Restore purchases on the subscription screen, or open the You tab, then Subscription.
  - New: If you paid and Paeonia stays locked, tap Restore purchases on the subscription screen, or open the You page, then Subscription.
- Line 80
  - Now: Open the You tab, tap Your profile, scroll to Account, tap Delete account, and confirm.
  - New: Open the You page, tap Your profile, scroll to Account, tap Delete account, and confirm.
- Line 87
  - Now: Open the You tab, tap Privacy and safety, and tap Download my data to request a copy of what you added.
  - New: Open the You page, tap Privacy and safety, and tap Download my data to request a copy of what you added.
- Line 95
  - Now: You can turn them off in the You tab, under Notifications.
  - New: You can turn them off on the You page, under Notifications.
- Line 117
  - Now: To report your partner, open the You tab, tap Privacy and safety, and tap the row that says Report and leave.
  - New: To report your partner, open the You page, tap Privacy and safety, and tap the row that says Report and leave.
- Line 154
  - Now: When you report a problem from the You tab, we keep what you write, any screenshots you attach, our reply and the status of the report.
  - New: When you report a problem from the You page, we keep what you write, any screenshots you attach, our reply and the status of the report.
- Line 162
  - Now: To stop, turn off Share my battery in the You tab, which deletes it.
  - New: To stop, turn off Share my battery on the You page, which deletes it.
- Line 189
  - Now: Turn off Show when I'm here in the You tab, and neither of you sees the other.
  - New: Turn off Show when I'm here on the You page, and neither of you sees the other.
- Line 204
  - Now: You can pause sharing at any time, on the map in the Us tab or from the menu next to the Share my location switch in the You tab, and stop it with that switch.
  - New: You can pause sharing at any time, on the map in the Us tab or from the menu next to the Share my location switch on the You page, and stop it with that switch.
- Line 261
  - Now: To delete your account in the app, open the You tab, tap Your profile, scroll to Account, tap Delete account, and confirm.
  - New: To delete your account in the app, open the You page, tap Your profile, scroll to Account, tap Delete account, and confirm.
- Line 294
  - Now: To withdraw your consent, open the You tab, then Privacy and safety, and turn off Share usage statistics.
  - New: To withdraw your consent, open the You page, then Privacy and safety, and turn off Share usage statistics.
- Line 295
  - Now: To get a copy yourself, open the You tab, then Privacy and safety, then Download my data.
  - New: To get a copy yourself, open the You page, then Privacy and safety, then Download my data.
- Line 356
  - Now: You can manage or cancel a subscription in Settings, then your name, then Subscriptions on your iPhone, or from the Subscription section of the You tab in Paeonia.
  - New: You can manage or cancel a subscription in Settings, then your name, then Subscriptions on your iPhone, or from the Subscription section of the You page in Paeonia.
- Line 356
  - Now: Tap Restore purchases on the subscription screen or in the You tab to bring back a purchase you already made, for example on a new phone.
  - New: Tap Restore purchases on the subscription screen or on the You page to bring back a purchase you already made, for example on a new phone.
- Line 378
  - Now: To report your partner, open the You tab, then Privacy and safety, and tap Report and leave.
  - New: To report your partner, open the You page, then Privacy and safety, and tap Report and leave.
- Line 392
  - Now: To delete your account, open the You tab in Paeonia, tap Your profile, scroll to Account, tap Delete account, and confirm.
  - New: To delete your account, open the You page in Paeonia, tap Your profile, scroll to Account, tap Delete account, and confirm.

### DPIA

`docs/privacy/dpia.md`, line 88, says "from the You tab". Say "from the You page" in version 12, which the developer signs.
