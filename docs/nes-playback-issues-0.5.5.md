# NES playback issues in Player 0.5.5

**One authored playlist entry stops early.** “Title Screen” in *Skate or Die 2 – The Search for Double Trouble* stops after 134.68 seconds of its 136-second playback plan. The other 146 affected native subsongs are absent from their files’ authored playlists.

All 716 files opened. Two local checks exercised all 20,834 native subsongs at Player commit `4af7bda0a1049c133e76c090743519049c8cfb0d` (TestFlight build 20). The full playback check rendered to Player’s endpoint, including any fade, and found 145 failures across seven files. The six-second check ran the decoder independently of the endpoint. It found 138 failures, including two additional subsongs in *Double Dragon* and *Sesame Street ABC - 123* whose normal playback plans completed.

To identify a song, match the SHA-256 of the complete original NSFe file and the **one-based native subsong number**. A single file contains multiple subsongs and can reorder them in its playlist. A dash in the title column means the file supplies no title. The tables record observed decoder errors. Successful rendering alone does not establish audio fidelity.

## Double Dragon.nsfe

SHA-256 `b5390bd307717b1b5b05ec5859f0184a8356f2db7f7090a84e5d552d113f2fd2`

Native subsong 43 completes its two-second plan. The decoder error occurs when rendering continues beyond that endpoint.

| Native subsong | Authored title | Check reporting the error | Decoder error |
| --- | --- | --- | --- |
| 43 | SFX: Barrel 2 | Six seconds only | Emulation error (illegal instruction) |

## Hudson Hawk.nsfe

SHA-256 `b161ef802d6efeb994c2811a5998a62f9f4430b3376d70ebee1509f128ab1b7a`

| Native subsong | Authored title | Check reporting the error | Decoder error |
| --- | --- | --- | --- |
| 47–48, 52–53 | — | Both | Emulation error (illegal instruction) |
| 50 | — | Full playback | Emulation error (illegal instruction) |

## Klax (Tengen).nsfe

SHA-256 `4d2b836555c5479e1cc88757ea5d41073d6ea3c92e4020dbd33e7636a0efdf4e`

| Native subsong | Authored title | Check reporting the error | Decoder error |
| --- | --- | --- | --- |
| 11, 15–16, 22–23, 32–33, 37–38, 47, 52, 60–61, 66, 75, 80, 88–89, 94, 104–105, 108–110, 113, 116, 119–121, 124, 128, 139, 143–144, 150–151, 160–161, 165–166, 175, 180, 188–189, 194, 203, 208, 216–217, 222, 232–233, 236–238, 241, 244, 247–249, 252 | — | Both | Emulation error (illegal instruction) |
| 12, 19, 26, 28–29, 35, 40, 42–43, 49, 54, 56–57, 63, 68, 71, 77, 82, 85, 91, 93, 96, 98, 101, 103, 122, 140, 147, 154, 156–157, 163, 168, 170–171, 177, 182, 184–185, 191, 196, 199, 205, 210, 213, 219, 221, 224, 226, 229, 231, 250 | — | Both | NSF guest work limit |

## Knight Rider.nsfe

SHA-256 `c9bfe749e81d549467d57756b115cfbe767b20a2a40fd71b2bf33844e43d4c87`

| Native subsong | Authored title | Check reporting the error | Decoder error |
| --- | --- | --- | --- |
| 41 | — | Full playback | Emulation error (illegal instruction) |

## Legend of Kage, The.nsfe

SHA-256 `f9ddc0cf43cc44f82c9c765e19b103ab0def0fefe9d42ac5b6683ebaf766e8a2`

| Native subsong | Authored title | Check reporting the error | Decoder error |
| --- | --- | --- | --- |
| 22 | — | Both | NSF guest work limit |

## Sesame Street ABC - 123.nsfe

SHA-256 `25ddbafc7eaeb6823b867d2d41c48b4db8e408896ed9f1d75dd8aa366929fcad`

Native subsong 29 has a zero-duration plan. Requesting audio from the decoder produces the error below.

| Native subsong | Authored title | Check reporting the error | Decoder error |
| --- | --- | --- | --- |
| 29 | — | Six seconds only | Emulation error (illegal instruction) |

## Skate or Die 2 - The Search for Double Trouble.nsfe

SHA-256 `feb82c17491ca10871ddb2f2dc455a9ecb844627c72823b8edd00cf1b22e97ec`

| Native subsong | Authored title | Check reporting the error | Decoder error |
| --- | --- | --- | --- |
| 1 | Title Screen | Full playback | Emulation error (illegal instruction) |

## Wheel of Fortune - Featuring Vanna White.nsfe

SHA-256 `c805c390d13e295472188175925436ae99c11ba3d87f882ce5f861b8b7be6ff0`

| Native subsong | Authored title | Check reporting the error | Decoder error |
| --- | --- | --- | --- |
| 4 | — | Both | NSF guest work limit |

## Willow.nsfe

SHA-256 `955c2367ee9eadf1b79edd9e56a5c0f339b26538630950f6018b8c3f92af6bf5`

| Native subsong | Authored title | Check reporting the error | Decoder error |
| --- | --- | --- | --- |
| 64, 90 | — | Full playback | Emulation error (illegal instruction) |
| 66, 79, 87, 89, 91, 93, 95, 97, 100, 109–110, 116, 118–120, 126, 128 | — | Both | NSF guest work limit |
| 80, 86, 103, 105 | — | Full playback | NSF guest work limit |
