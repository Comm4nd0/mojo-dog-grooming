# Changelog

The `## [x.y.z]` section for a version is what customers read on the App Store.
`tools/appstore_release.py` lifts the text between that heading and the next one
and posts it as "What's New in This Version", so write it for Jess's clients,
not for whoever is reading the diff. Apple caps it at 4000 characters.

Add what you change under **Unreleased** as you go. `tools/release.sh` renames
that heading to the version being cut, so there is nothing to remember at
release time — but it refuses to release with nothing under it, because blank
release notes on the App Store are worse than a delayed release.

Mojo and Co has not been released to the App Store yet. Everything below is
either on TestFlight or waiting for the first tag.

## [Unreleased]

- Signing out on one phone or tablet no longer signs you out on the others.

- The app now locks again after five minutes in the background, if you have turned
  on fingerprint or face unlock.

- Behind the counter, repeat bookings carry on for as long as they are wanted, and can
  be changed or stopped from More. Leaving a form with changes on it asks first.

- Behind the counter, a family groomed together gets one invoice that names what was
  done, and grooms with no invoice yet are listed.

- Behind the counter, a note written on a booking now comes up when that groom
  starts, for every dog in the visit, and bookings with a note are marked in the diary.

- Adding a dog is simpler: leave handling unassessed until the first visit,
  start from recorded breed styles and expand individual instructions only when needed.

- Doguments now saves its offline copy quietly in the background.

- Completing a timed groom card now prepares a draft invoice for review. It
  keeps the booking's quoted price, supports offline uploads and walk-ins,
  and avoids creating another invoice when a groom is uploaded again.

- Behind the counter, start a named walk-in groom before making a dog profile,
  then assign the finished groom to the right dog later.
- Doguments and groom timers now work offline after the records have been saved
  on the device. Finished grooms upload when the connection returns and the app is open.
- Blocked diary time has colour categories, dog profiles link straight to breed
  standards and bookings, and owners' invoices are available on their profiles.
- Home grooming and what owners expect from a groom now have separate fields.

Getting back into your account no longer means starting again.

- Forgotten your password? There's now a link on the sign-in screen. Mojo and Co
  will send you a way to set a new one.
- Sign in with your email address as well as your username — whichever you
  remember, in whatever capitalisation.
- Unlock the app with Face ID or your fingerprint instead of typing a password
  every time. Turn it on from the account menu; it's per account, so you can
  lock one and not another.
- Creating an account now asks for your password twice, so a typo can't leave
  you locked out of an account you just made.
- Your dog's profile now shows a groom report for every visit: what was done,
  anything that had to wait and why, and how they were on the day.
- When you ask for an appointment, the request form now tells you straight
  away if that time isn't available, so you can pick another rather than
  waiting to hear back.
- If you book more than one dog in at a time, they now go in as one visit with
  one length, so the diary shows how long you'll actually be with us.
- Behind the counter, the groom card can now be filled in while the groom is
  still being timed, so anything found in the health check goes on the record
  the moment it's found rather than at the end.
- Behind the counter, a dog can now be taken off the main list from its
  profile, or deleted outright.
- Behind the counter, the dog and client forms have a Save button at the top
  as well as the bottom, so a one-line change doesn't mean scrolling the
  whole card.
- Behind the counter, Time a groom sits at the foot of the dog's profile next
  to Book a groom, instead of floating over the page.
