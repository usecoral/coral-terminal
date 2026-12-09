# Security

## Report a problem privately

Email **contact@usecoral.app** with "Security" in the subject, or use GitHub's **Report a vulnerability** button on this repository's Security tab. Please don't open a public issue for a security problem.

Tell us what you found, the version (Settings › About), and the smallest steps that show it. We aim to reply within 3 working days, keep you posted until it's fixed, and credit you in the release notes if you'd like.

## What counts

Coral Terminal draws lines it means to hold. A way across any of these is a security problem:

- A program that isn't Coral Terminal talks to its session host as if it were the app: reads or types into a session, answers an agent's permission ask, or stops sessions.
- A mod does something its powers don't allow, or without the person's yes: runs a command, reaches the internet, changes or reads files.
- A repository, a program's output or a web link makes Coral Terminal act without the person's click.
- A permission ask is allowed when it should have been refused or left to the person.

## Versions

Fixes go into the latest release, which updates itself. Please check that what you found still happens there.

## Good faith

We won't take action against research done in good faith: on your own machine, with your own accounts and data, without harming others or their data, and reported to us before it's made public.
