# stew

> This README file is 100% human-written; AI_README.md is written by AI and contains technical details that haven't yet been manually reviewed.

A Discord bot that tags `@everyone` on the server when someone joins or switches voice channels; saves the trouble of having to message everyone manually to ask for meetups.

Intended to be used in small friend group servers where spam is not an issue. Written / vibed in Lean mostly for fun.

Let your friend group voice chat be a perpetual stew uwu

# Setup

> More details are in AI_README.md

Create a new Discord app, and get its application ID.

Then, create a new bot, and get its token.

Finally, enable developer settings in Discord, right-click the channel you want to use for join announcements, and select the option to copy the channel ID.

Clone this repo and create a `credentials.yaml` file in the root directory:

```yaml
token: "your-bot-token"
channel_id: "1234567890123456789"
```

Invite the bot to your server:

```
https://discord.com/oauth2/authorize?client_id=<Application ID>&scope=bot&permissions=134144
```

And also build and run the bot on whatever machine you want.
