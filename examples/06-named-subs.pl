#: Named subs are always broken, short anonymous ones may stay on one line
sub name ($self) { return $self->{name} }
my @adults = grep { $_->age >= 18 } @people;
