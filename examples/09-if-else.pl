#: if / elsif / else
if ($level eq 'error') { $self->capture($event) }
elsif ($level eq 'warning' && $self->{options}{capture_warnings} && !$event->{handled}) { $self->breadcrumb($event) }
else { return }
