# Flight Master Alert

A World of Warcraft: Forever addon (Interface 16001) that reminds you to learn new flight paths when you get close to a flight master.

## Features

- A popup with the flight master's location, and its distance and direction as you move. It goes away when you learn the flight path or move away.
- Click the popup's icon to track the flight master. Right-click it to ignore that flight master on this character.
- A sound and chat message when you first get close. A raid-warning message is shown instead of the popup when the popup is turned off.
- Adjustable alert distance, from 50 to 500 yards (200 by default).
- Skips the other faction's flight masters, and stays quiet while you're on a flight path, dead or in an instance.

## First use on a character

Talk to any flight master once on each continent to start alerts there. The game only shows which flight paths a character knows on the flight map, so until then the addon stays quiet instead of alerting for ones you may already have. A chat message reminds you about this when you log in.

## Settings

Open the settings with `/fma`, or from **Options > AddOns > Flight Master Alert**.

## Commands

| Command | Effect |
| --- | --- |
| `/fma` | Open the settings |
| `/fma help` | Show current settings and the list of commands |
| `/fma toggle` | Turn alerts on or off |
| `/fma popup` / `sound` / `chat` | Turn each part of the alert on or off |
| `/fma distance 200` | Set the alert distance in yards |
| `/fma list` | List the flight masters on this continent you haven't learned, closest first |
| `/fma unignore` | Alert again for ignored and dismissed flight masters |
| `/fma reset` | Reset the popup position |
| `/fma test` | Trigger a sample alert |

## Installation

Copy this folder to `World of Warcraft\_forever_\Interface\AddOns\FlightMasterAlert`.

## License

MIT, see [LICENSE](LICENSE).
