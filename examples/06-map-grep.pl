#: map / grep chains
my $bytes = sum0 map { length $_->payload } grep { $_->type eq 'attachment' } $envelope->items->@*;
my %seen = map { $_ => 1 } @names;
