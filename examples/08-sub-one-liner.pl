#: Named subs
sub is_enabled ($self) { return !!$self->{dsn} }
has transport => sub { My::Transport::HTTP->new };
