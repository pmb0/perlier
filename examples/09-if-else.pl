#: if / elsif / else
#: Blocks always broken, `else` cuddled; a long condition breaks inside its parentheses.
if ($level eq 'error') { $self->capture($event) }
elsif ($level eq 'warning' && $self->{options}{capture_warnings} && !$event->{handled}) { $self->breadcrumb($event) }
else { return }
