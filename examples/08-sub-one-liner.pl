#: Named subs
#: Always broken, like a Prettier function declaration. Anonymous one-statement subs may stay on one line.
sub is_enabled ($self) { return !!$self->{dsn} }
has transport => sub { Sentry::Transport::HTTP->new };
