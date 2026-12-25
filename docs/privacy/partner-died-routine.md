# When someone writes that their partner has died

Version 1, 25 December 2026. The support page has a section for them, "If your partner has died" / "Hvis partneren din er død".

Hjalmar answers these himself, the same day if he can. Use the person's name, and the partner's name only if they used it first.

## Before you answer

1. **Who is writing?** The partner who is left, or someone in the family. If it isn't clear, ask.
2. **Never ask for proof of the death.** Nothing below gives the writer anything from the other person, so there is nothing to prove. The claim may be false, and someone could use it to learn about a partner. So nobody gets the other person's content, account, name or activity, whoever they are.
3. **Change nothing on the server yet.** Above all, don't delete the account of the one who died. That ends the relationship, hides everything for the one who is left, and deletes it after about 30 days. It can't be brought back.

## The partner who is left

Say this in the first answer, in this order:

1. That you're sorry, in one sentence.
2. That everything they shared is still there, and what would make it disappear: leaving, or either account being deleted.
3. How to save it: Download my data for what they added, screenshots for what the partner wrote, and iCloud Keychain on, because the partner can no longer help them open the history on a new phone.
4. How to stop the reminders: You, then Notifications. The birthday is under You, then Important dates.
5. If the partner paid, that you can give them access for free. Ask for their support code.

Don't offer more in the first answer, and don't set a deadline.

### Free access

They tap "Copy support code" in You and send it. The code is their account ID. Then check two things, read only:

- They are in an active couple.
- The other person bought the couple's latest subscription, and the writer has no active one of their own (`storekit_transactions`).

If both fit, Hjalmar runs `entitlementGrants:create_entitlement_grant` with the kind `lifetime` and the reason "support". The reason never mentions a death. A false claim costs one subscription.

The check can fail for innocent reasons, such as a wrong code, a subscription that has already run out, or a relationship that was ended by mistake. So don't end with a no.

- If the code doesn't match an account, ask kindly for it again.
- Otherwise Hjalmar decides. Until then, say only that you're looking into it.

Never tell them what you saw about the other person, such as whether they pay, when their subscription ends or when they last used the app.

### What they may ask

- **What the partner wrote, as a file.** We have no key. Their own phone can show it, so they can take screenshots.
- **Whether a letter is waiting.** Don't look it up. A letter with a date arrives by itself on that day, as long as they stay in the relationship. It belongs to the one who wrote it.
- **To stop the counting.** "Together since" can be changed but not removed. Say so.
- **To pair with someone new.** They have to leave this relationship first, and then everything in it disappears. Say it before they do it.
- **To delete everything.** They can do it in the app. Ask once if they have saved what they want, then help.

## Someone in the family

- We can't open the account or anything in it. What is in it also belongs to the partner who is left.
- Don't say who the partner is, or whether there is one.
- If they want the account deleted, say that it can affect someone else and that you will come back to them. Write to the partner who is left and wait for their answer.
- Only Apple can stop the subscription. [Apple's page about a family member's account](https://support.apple.com/en-us/102431) covers access and deletion. It doesn't mention subscriptions, so they may have to call Apple.

## Afterwards

The conversation is deleted 12 months after it ended, like all support email. Don't write the death down anywhere else.

## A first answer to change

Keep the part in brackets only if they wrote that the partner paid.

> Hei [navn]
>
> Det var vondt å høre. Jeg kondolerer.
>
> Alt dere har delt i Paeonia, er der fortsatt. Det forsvinner bare hvis du forlater forholdet, eller hvis en av kontoene blir slettet, så vent med det til du har tatt vare på det du vil ha.
>
> Du kan laste ned det du selv har lagt inn, fra Deg og Personvern og trygghet. Det [navnet til partneren] har skrevet, kan bare du åpne. Ta skjermbilder av det du vil beholde. Sjekk også at iCloud-nøkkelring er på, så du ikke mister tilgangen hvis noe skjer med telefonen.
>
> Hvis påminnelsene er vonde å få, kan du slå dem av under Deg og Varsler.
>
> [Du skal ikke måtte betale for å lese det dere har skrevet. Trykk på «Kopier supportkode» under Deg og send meg koden, så ordner jeg det.]
>
> Det er bare meg som lager Paeonia, så du kan svare rett på denne når som helst.
>
> Hjalmar

> Hi [name],
>
> I'm so sorry for your loss.
>
> Everything you shared in Paeonia is still there. It only disappears if you leave the relationship, or if one of the accounts is deleted, so please wait with that until you've saved what you want.
>
> You can download what you added yourself from You, then Privacy and safety. Only you can open what [partner's name] wrote, so take screenshots of anything you want to keep. Check that iCloud Keychain is on too, so you don't lose access if something happens to your phone.
>
> If the reminders hurt, you can turn them off under You, then Notifications.
>
> [You shouldn't have to pay to read what you wrote to each other. Tap "Copy support code" in You and send me the code, and I'll sort it out.]
>
> I make Paeonia on my own, so you can reply to this whenever you like.
>
> Hjalmar
