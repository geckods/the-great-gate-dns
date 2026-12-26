# Concept

## What this is

A gate in front of the services that take more time than you meant to give them, where the only
way through is a short conversation: what you came for, how long you need, and a yes/no.

Three parts, and none of them is a blocker in the ordinary sense:

1. **Default closed.** The services in the registry are blocked at the DNS layer for every device
   that uses the resolver. There is no toggle in a browser toolbar to switch off.
2. **A gatekeeper that is not you.** The key is held by an agent outside the moment of impulse. You
   do not click "allow"; you ask, in words, and the agent reads the reason back to you.
3. **A clock.** Access is granted for N minutes and re-blocks itself when they are up — no
   willpower needed to close the door, and no silent extending. Each grant is a new request.

## Why friction, and why *this* friction

Most site blockers are trivially switchable, which makes them reminders rather than gates. The
usual answer is more friction — a password, a puzzle, a waiting period. That treats the problem as
a lack of effort at the moment of temptation, and it tends to select for faster mashing rather than
more thinking.

What is different here is not the size of the obstacle. It is that the obstacle asks a question
you have to answer in words, and then comes back with your own answer: *"Unblock Reddit for 30 min
to 'check a bike repair thread'?"* Naming the reason is the pause. Often writing it down is enough.

## The negotiation model

```
you:   unblock reddit
agent: What do you need Reddit for?
you:   check a bike repair thread
agent: How long?
you:   30 minutes
agent: Unblock Reddit for 30 min to "check a bike repair thread"?  [Yes, unblock] [Cancel]
you:   Yes, unblock
agent: Unblocked Reddit for 30 minutes. Will re-block at 12:30.
```

If the first message already has service, purpose and duration, the agent skips to confirmation.
The agent never unblocks without a stated purpose, and it never unblocks after a question is left
unanswered.

## What it records

`data/unblocks.jsonl` is an append-only line per granted exception: timestamp, service, duration,
purpose. That log is the only honest record of how the gate is actually being used — and the first
place to look if the purpose column stops being informative.

## Known failure mode: the declaration becomes a rubber stamp

Observed in live use, twice:

- On an earlier gate implementation, genuine entries for months gave way to keyboard-mash input,
  and the log was abandoned mid-session.
- On this one, the drift is slower: the same site, the same handful of phrases, repeating.

A longer minimum length or a harder puzzle does not fix this — it selects for faster mashing. The
friction was never the load-bearing part; the *timing* of the pause was, and the honesty of what is
typed into the field is not something the system can enforce. Anyone building on this should treat
"what the purpose field contains" as data to be read, not as proof that the pause worked.

## What DNS gives you, and what it doesn't

DNS is the layer that *already exists* and *already binds every client*: no app to install, no
browser extension, no cooperation from the thing being gated. That is why the gate sits there.

It is also the layer that native mobile apps routinely walk around, by using their own encrypted
DNS or hardcoded addresses. `docs/LIMITATIONS.md` describes exactly where it holds and where it
does not. The short version: it works for browsers and for anything that respects the network's
resolver, and it does not stop an app that insists on its own.
