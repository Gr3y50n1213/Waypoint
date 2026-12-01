# Health data: the rules the code follows

Heart rate and effort are health data. Many privacy laws want a clear, separate yes before they
are stored or shown. The code keeps to these rules; the comments that cite this file mean them.

1. **Backing up health data is the member's choice.** It is asked once after sign-in. Nothing
   containing health data goes up before a yes. The choice can be changed in Settings, Your data.
2. **A no empties the server's copy** of health items and leaves every phone's copy untouched
   (`PUT /v1/backup/health`; the rules for off and on again are in `docs/sync.md`). Backups of
   health data are locked on the phone, like everything private.
3. **Heart rate is left out of public activities** until the member says yes, asked once, with a
   note that the server and anyone can then read it.
4. Agreeing to the terms and the community rules is one box at sign-up; the privacy policy is
   linked, with nothing to tick.
