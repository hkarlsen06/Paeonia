// App Store captions say "your partner", never a gendered pronoun, in English or Norwegian.
const gendered = /\b(he|him|his|she|her|hers|han|ham|hans|hun|henne|hennes)\b/i;

export function assertNoGenderedPronoun(text, locale) {
  const match = text.replace(/<[^>]+>/g, ' ').match(gendered);
  if (match) throw new Error(`Gendered pronoun "${match[0]}" in a ${locale} caption. Say "your partner": ${text}`);
}
