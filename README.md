# Cinemana room stickers + GIF
Tweak dylib injected into Cinemana_5_0_0.ipa. Adds a 😊 button to the watch-room chat input
(stickers + GIF). Messages are plain chat text (`~stk:😂`, `~gif:<giphyId|https url>`).
Optional secret `GIPHY_KEY` enables Giphy search in the GIF tab; without it the GIF tab accepts pasted Giphy/Tenor/Imgur links.
Run the "Build" workflow; the compiled dylib lands in the `dist` branch.
