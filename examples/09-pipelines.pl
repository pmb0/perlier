#: map / grep / sort pipelines get one stage per line
my @names = map { $_->name }
    sort { $a->last_login <=> $b->last_login }
    grep { $_->is_active && !$_->is_bot } $team->members;
