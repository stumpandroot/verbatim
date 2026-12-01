# December 2026: research notes

## What you'll find

`new-names.json` holds 20 candidates. All 20 went in. By confidence: 9 medium and 11 low.

- **AI:** GPT-6.2, GPT-6.2 Astra, GPT-6.2 Sol, Gemini 4 Neon, Gemini 4 Hydrogen, Gemini 4 Carbon, Claude Fable 5.2, and Claude Mythos 5.2.
- **Film and video:** LUMIX SHX1.
- **Medical (off by default):** Ekitna, Welgemda, Livsayis, Infilbray, Lembaz, Nelkarmi, Wilserdly, Klygefa, Pimjetmi, Sunharbo, and Hibsago, the novel drugs the FDA approved from October 20 to November 24, 2026.

This patch also carries November's 15 changes (`research/2026-11/`), because the November pull request (#1) can't merge: main was rewritten after it was opened, and the two histories share no commit. November's terms aren't on main.

## Evidence

- **OpenAI:** openai.com refused a direct fetch again. The spellings rest on the openai.com URL (`introducing-gpt-6-2-astra-sol`), Anthropic's own page writing "GPT-6 Astra", and release trackers (Digital Applied, TecAdmin).
- **Google:** blog.google, read directly: "Introducing Gemini 4 Neon" (November 18) and "Gemini 4 Hydrogen: everyday coding and agentic workflows for developers" (November 12). Both name Gemini 4 Carbon.
- **Anthropic:** anthropic.com, read directly: "Introducing Claude Fable 5.2 and Claude Mythos 5.2" (November 9).
- **Panasonic:** news.panasonic.com, read directly: "Panasonic Announces the LUMIX SHX1" (November 17).
- **FDA:** fda.gov "Novel Drug Approvals for 2026", read directly (content current as of November 24). FDA writes brand names in title case.

No source documents a speech engine's output for these names. Each AI and camera form starts with "gpt", "gemini 4", "claude", or "lumix", so none is ordinary English, and the fix is casing, a hyphen, or digits for spoken numbers. The drug brands get one heard form each, the brand in lowercase. That fixes casing and boosts recognition when Medical is on, and it can't turn one drug into another.

## Left out on purpose

- **Spelled-out "gemini four neon", "gemini four hydrogen", and "gemini four carbon":** without a comma, "She's a Gemini four neon signs…" changes. They're in `negatives.txt` now.
- **Ordinary words:** Meta's Muse Ember, OpenAI's ChatGPT Space and Dots, Google Tabletop, and Genie 4.
- **Words of the year:** maxxing (Dictionary.com), mogging (Collins), human (Cambridge), slopaganda (Oxford), and pervert glasses (Macquarie). Their misheard forms are ordinary English ("maxing", "slop propaganda"), and no source shows a non-word misspelling. Merriam-Webster hasn't announced its 2026 word yet.
- **Couldn't verify on the brand's site:** GPT Image 2.6 Flare and Sunburst (sources disagree on the name), GPT-Live-1.1, and Microsoft's MAI Code 2.
- **Already right:** "claude fable 5.2" and "claude mythos 5.2" with digits, through November's Claude Fable and Claude Mythos terms. Apple's November news (Siri AI, Apple Podcasts Replay) adds no new spellings.
- **Everyday fixes:** none this month.

## Notes for Tim

- If you merge this, close #1. This branch has everything #1 had, rebuilt on today's main.
- November's "gemini four argon" is still a heard form. It's less likely than "four neon signs", but it's the same shape. Dropping it removes the risk.
- GPT-6.2 Astra and Sol rest on the openai.com URL, not the page text. Check the page title if you want a primary source before shipping.
- GPT-6.1 and GPT-6.1 Terra (from November) stay. One report says OpenAI retired 6.1 in November, but people still say the name.
