# AI disclosure

This page says how PCEHeroTN is made and how much of it an AI wrote.

## These are ports

I did not invent any of this. PCEHeroTN takes work that other people made and brings it to one more platform, the Tang Nano 20K:

- the PC Engine core is Gregory Estrade's (Torlus) FPGAPCE, with the CPU, sound chip and clock logic of the MiSTer TurboGrafx16 core (Sorgelig, srg320, greyrogue, Kitrinx, dshadoff) and the video chips of the MiST TurboGrafx16 core
- the SDRAM controller comes from Till Harbaum and Mateusz Nalewajski (NanoMig); Alastair M. Robinson's PC Engine work and write-ups showed how to feed the PC Engine from SDRAM
- the framework, the menu, the SD card and USB link and the Pico firmware come from Till Harbaum and the MiSTle-Dev family (FPGA-Companion, MiSTeryNano)
- the SD card reader is WangXuan95's (with writing added by lfantoniosi) and the HDMI video and sound is Sameer Puri's
- the PC Engine and its games belong to NEC, Hudson Soft and the game makers

I stand on the shoulders of giants, and all the credit goes to them. The full list is in [CREDITS.md](CREDITS.md). If I have forgotten someone, tell me and I will add them.

## I use Claude

I use Claude (Anthropic's AI, through Claude Code) wherever I can, because it lets me bring more cores to this platform than I could on my own. Claude wrote most of the code, the tests and these pages. By my estimate that is roughly 80% of the work. What I do:

- decide what to build, and in what order
- run every build on real hardware (the Tang Nano 20K)
- test everything I am able to test, and say what I could not
- correct what is wrong and make the small changes myself

Most of the work was done in several Claude Code sessions, each with its own job: one that designs and writes the RTL, one that runs the Gowin builds on a Windows PC and reports the numbers, and others that simulate and review. Their working notes are in a private repository and are not published here.

## How well it is tested

The Status section of the [README](README.md) lists what I have seen working on my board and what I have not. Much of `sim/` is simulation only, and a simulation that passes is not proof that something works on the board. My notes record builds that passed the timing checks and still did not boot. AI-written code can contain mistakes that I did not notice. If you find one, please open an issue.

## The commits are the record

This repository has 485 commits, from 2026-08-23 to 2026-10-10. 437 of them (90 percent) carry a `Co-Authored-By: Claude` line, and the line names the model: Claude Opus 5 (137 commits), Opus 5.5 (71) and Sonnet 5 (229). The 48 commits without such a line are build results, measurement rounds and small fixes from August and September 2026, and I have not looked at them one by one. The line says that Claude worked on a commit, not how much of it, so the 80 percent above is my own estimate and not something the history can prove. `git log --format=%B | grep -c '^Co-Authored-By: Claude'` counts the lines.

The history was filtered out of my private working repository, so it only holds commits that touched the files published here. Before it was published I removed from the commit messages the links to private Claude sessions, and I replaced the names of people in a few messages and comments that referred to private chat conversations. Apart from those lines the code and the dates are as they were.

## If you do not want AI-assisted work

That is fair, and you do not have to use it. The licences are listed in [NOTICE](NOTICE) and the `licenses` folder, so you can read exactly what it is.
