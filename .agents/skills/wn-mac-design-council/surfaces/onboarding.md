# Onboarding states

Surface: everything a person sees before and while adding a profile: the welcome screen, Sign In (private
key import: field, paste, reveal, validation errors, loading), Sign Up (name, photo, about, create), the
account setup guide steps after creation (profile step, relay step, any finish step), the exit/close
controls, menus and sheets opened from these screens, and the Add Profile sheet when opened from a
signed-in window. Out: the messenger window behind, Settings.
Light only, demo `-uiFixture showcase -councilState onb` (no profiles signed in → welcome), window 1280 × 820.
Captured by GPT-6.2 Sol (computer use) driving White Noise Dev only. Nothing here is real: keys and
profiles are fixture data on an in-memory runtime.

| # | id | State | How |
|---|---|---|---|
| 1 | onb-welcome | Welcome screen (no profiles) | launch |
| 2 | onb-signin | Sign In, empty key field | Sign In |
| 3 | onb-signin-typed | Sign In with a key typed (masked) | type any nsec-looking text |
| 4 | onb-signin-revealed | Same with the key revealed, if there is a reveal control | reveal |
| 5 | onb-signin-error | Invalid key error | submit "nsec1invalid" |
| 6 | onb-signin-loading | Signing in progress ("Signing In…") | submit the demo key (see notes); capture within 6 s |
| 7 | onb-signup | Sign Up, empty | Sign Up |
| 8 | onb-signup-filled | Sign Up with name and about filled | type |
| 9 | onb-signup-photo | Photo menu/picker from Sign Up | the photo control; Cancel after |
| 10 | onb-signup-error | Sign Up validation (e.g. empty name submit), if any | submit empty |
| 10b | onb-setup-guide | Setup guide checklist ("A little more to do") | after #6, when the guide appears |
| 11 | onb-setup-profile | Setup guide ("A little more to do") and its profile step | after #6: the guide, then Review and Continue |
| 12 | onb-setup-relays | Setup guide: relay step | on the profile step, Not Now (or Save); then Review and Continue |
| 13 | onb-setup-done | "You’re ready to chat", then the messenger | on the relay step, Use Default Relays; then Open Chats |
| 14 | onb-exit | The exit/close control or its confirmation, if any | from Sign In/Up |
| 15 | onb-add-profile-sheet | Add Profile sheet over a signed-in window | relaunch with `-councilState info`, sidebar switcher → Add Profile… |
| 16 | onb-narrow | Welcome at minimum window width | `-councilState onb-narrow` |

Notes:

- Demo key for Sign In: `nsec130hghf03l2m0enlk4wgrrt0krmez57sm2fupxuqj99fd0j4y8plshvz4hp` (a
  throwaway key derived from a public phrase; it only reaches the in-memory runtime). Any
  `nsec1` + 58 bech32 characters is accepted; anything else, such as `nsec1invalid`, fails with the
  sign-in error. The first accepted sign-in after launch is held for 6 s, then goes on.
- The setup guide (#11–#13) follows **Sign In** only. Sign Up creates the demo profile (Noa Reyes,
  no chats) and opens the messenger directly, as the app does for real; there is no setup guide
  after Sign Up to capture.
- Run two passes, each on a fresh launch of `-councilState onb`: (1) #1–#5, #7–#10, #14 without
  signing in or creating; (2) #6 → #11 → #12 → #13 in one go. The hold and the setup walk happen
  once per launch, and a profile added in one pass blocks the other, so relaunch to repeat either.
