./notify --help

On Linux the notification goes to the desktop's notification server with the applet's name and icon; only `--sound default` plays a sound there (the desktop's message sound). Without a notification server it prints why and exits -1.

```
NAME
	notify - send user notification

SYNOPSIS
	notify [options] "Notification Message"

DESCRIPTION
	notify sends user notification
OPTIONS
	-h,--help
		Print this help and exit
	-t,--title
		Notification title string. "notify" is default if not specified
	-s,--subtitle
		Subtitle string
	-d,--sound
		Sound name. Use "default" or any system sound name:
		Basso, Blow, Bottle, Frog, Funk, Glass, Hero, Morse, Ping, Pop, Purr, Sosumi, Submarine, Tink
	-b,--button
		Button string
	-u,--user-info
		User info string
EXAMPLES
	notify -t "My Title" -s "My Subtitle" "My Notification"
```
