# TEST FIXTURE: a deny source (frozen contract C1) for the publicguard git
# scan tests. Every term is invented. The engine sources this with
# PUBLICGUARD_REPO exported, then reads FAMILIES and the <F>_DENY / <F>_CANARY
# pair of each family, plus IDENTITIES, EXCLUDES, NO_OPINION and the
# ACCEPTED_* lists. Bash 3.2 compatible.

# A PCRE each, and a string it must match (the engine proves the pattern on it).
WORK_DENY='acmecorp|\bqux\b'
WORK_CANARY='the acmecorp ledger'

MISC_DENY='bluewidget'
MISC_CANARY='a bluewidget here'

PROJECT_DENY='orchidproject'
PROJECT_CANARY='orchidproject notes'

PERSONAL_DENY='jane\.roe@example\.test'
PERSONAL_CANARY='mail jane.roe@example.test'

SITE_DENY='newsy\.example'
SITE_CANARY='from newsy.example today'

# Any four-digit-year date, except the placeholder 2000-01-01 (the lookahead).
DATE_DENY='\b(?!2000-01-01\b)[0-9]{4}-[0-9]{2}-[0-9]{2}\b'
DATE_CANARY='on 2031-04-05 it'

# A home-directory path. The canary is joined from two pieces so this file does
# not hold one whole.
HOMEPATH_DENY='/(Users|home)/[A-Za-z0-9._-]+/'
HOMEPATH_CANARY="see /Us""ers/ghost/file"

IDENTITY_DENY='@fixture\.invalid$'
IDENTITY_CANARY='ghost@fixture.invalid'

case "${PUBLICGUARD_REPO:-}" in
  octo/crawler)
    FAMILIES='WORK MISC PROJECT SITE DATE'
    IDENTITIES=0
    EXCLUDES=(':(exclude)*.lock')
    ;;
  octo/silent)
    NO_OPINION=1
    ;;
  *) # octo/dots, and any repository not named above
    FAMILIES='WORK MISC PERSONAL PROJECT HOMEPATH'
    IDENTITIES=1
    ;;
esac
