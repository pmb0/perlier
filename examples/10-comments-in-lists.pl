#: Comments and blank lines in lists
#: Comments stay where they are, a blank line between elements stays (at most one).
my @integrations = (
    'DieHandler',   # always first
    'Logging',


    # only when loaded
    'DBI', 'LwpUserAgent',
);
