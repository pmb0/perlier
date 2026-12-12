package Perlier::Printer;
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);

# Lays out a Perlier::Doc in the given width. Same algorithm as Prettier's
# printDocToString: a group is printed flat if its flat form, together with
# whatever must follow on the same line, fits the remaining width; else its
# lines break - all of them, never some. Only a fill breaks some of its
# lines: those before content that does not fit.

use Exporter 'import';
our @EXPORT_OK = qw(print_doc columns);

use constant { FLAT => 0, BREAK => 1 };

# One indentation level, and the tab stops of whitespace a range keeps
use constant STEP => 2;

# Options: width, indent (of the doc's lines, in columns), lead (the
# whitespace that makes that indent, as written; else spaces), column
# (where its first line starts; the indent by default)
sub print_doc($doc, %opt) {
  my $width = $opt{width} // 80;
  my $base = $opt{indent} // 0;
  my $lead = $opt{lead};
  my $margin = sub ($n) {
    defined $lead && $n >= $base ? $lead . ' ' x ($n - $base) : ' ' x $n;
  };
  _propagate_breaks($doc);

  my @out;
  my $pos = $opt{column} // $opt{indent} // 0;
  my @suffix;
  my @cmds = ([$opt{indent} // 0, BREAK, $doc]);
  my %modes; # group id => the mode it was printed in
  my %layout = (modes => \%modes, width => $width);

  while (@cmds) {
    my ($ind, $mode, $d) = @{pop @cmds};
    if (!ref $d) {
      push @out, $d;
      $pos = _advance($pos, $d);
      next;
    }
    if (ref $d eq 'ARRAY') {
      push @cmds, [$ind, $mode, $_] for reverse @$d;
      next;
    }
    my $t = $d->{t};
    if ($t eq 'indent') {
      push @cmds, [$ind + STEP, $mode, $d->{c}];
    } elsif ($t eq 'group') {
      my $m =
        $mode == FLAT && !$d->{brk}
          ? FLAT
          : !$d->{brk} &&
            _fits([$ind, FLAT, $d->{c}], \@cmds, $width - $pos, \%layout)
            ? FLAT
            : BREAK;
      $modes{$d->{id}} = $m if defined $d->{id};
      push @cmds, [$ind, $m, $d->{c}];
    } elsif ($t eq 'cgroup') {
      my @states = @{$d->{states}};
      if ($mode == FLAT && !$d->{brk}) {
        push @cmds, [$ind, FLAT, $states[0]];
        next;
      }
      my $chosen;
      if (
        !$d->{brk} &&
        _fits([$ind, FLAT, $states[0]], \@cmds, $width - $pos, \%layout)
      ) {
        $chosen = [$ind, FLAT, $states[0]];
      } else {
        # Like Prettier: an alternative is tried as printed flat; groups
        # inside it that must break still do.
        for my $i (1 .. $#states - 1) {
          my $try = [$ind, FLAT, $states[$i]];
          if (_fits($try, \@cmds, $width - $pos, \%layout)) {
            $chosen = $try;
            last;
          }
        }
        $chosen //= [$ind, BREAK, $states[-1]];
      }
      push @cmds, $chosen;
    } elsif ($t eq 'fill') {
      push @cmds, _fill($ind, $mode, $d, $width - $pos, \%layout);
    } elsif ($t eq 'if_break') {
      my $m = defined $d->{group} ? $modes{$d->{group}} // FLAT : $mode;
      push @cmds, [$ind, $mode, $m == BREAK ? $d->{brk} : $d->{flat}];
    } elsif ($t eq 'line_suffix') {
      push @suffix, [$ind, $mode, $d->{c}];
    } elsif ($t eq 'line') {
      if ($mode == FLAT && !$d->{hard}) {
        next if $d->{soft};
        push @out, ' ';
        $pos++;
        next;
      }
      if (@suffix) {
        # Print the pending trailing comments first, then this line again.
        push @cmds, [$ind, $mode, $d], reverse @suffix;
        @suffix = ();
        next;
      }
      _trim_trailing(\@out) if !$d->{keep_space};
      if ($d->{literal}) {
        push @out, "\n";
        $pos = 0;
      } else {
        push @out, "\n" . $margin->($ind);
        $pos = $ind;
      }
    } elsif ($t eq 'break_parent') {
      # only a marker for _propagate_breaks
    } else {
      die "unknown doc command '$t'";
    }

    if (!@cmds && @suffix) {
      push @cmds, reverse @suffix;
      @suffix = ();
    }
  }
  _trim_trailing(\@out);
  return join '', @out;
}

# The commands for the first content and separator of a fill, and the fill
# of the rest, as Prettier's: the separator stays flat if the content after
# it fits too. What follows the fill is not measured. The rest is the same
# fill from a later part on: copying it each time would be quadratic.
sub _fill($ind, $mode, $d, $rem, $layout) {
  my $from = $d->{from} // 0;
  my $parts = $d->{parts};
  my $left = @$parts - $from;
  return if $left <= 0;
  my ($content, $separator, $next) = @$parts[$from .. $from + 2];
  my $fits = sub ($doc) { _fits([$ind, FLAT, $doc], [], $rem, $layout, 1) };
  my $content_mode = $fits->($content) ? FLAT : BREAK;
  return [$ind, $content_mode, $content] if $left == 1;
  my $separator_mode =
    $left == 2
      ? $content_mode
      : $fits->([$content, $separator, $next])
        ? FLAT
        : BREAK;
  # Popped in reverse: content, separator, then the rest
  return (
    [$ind, $mode, { %$d, from => $from + 2 }],
    [$ind, $separator_mode, $separator],
    [$ind, $content_mode, $content],
  );
}

# How wide text on one line is, with tabs to the next tab stop
sub columns($text) {
  my $col = 0;
  $col = $_ eq "\t" ? $col + STEP - $col % STEP : $col + 1 for split //, $text;
  return $col;
}

# Width is counted in characters; the caller hands in decoded text.
sub _advance($pos, $text) {
  my $nl = rindex $text, "\n";
  return $nl < 0 ? $pos + length $text : length($text) - $nl - 1;
}

sub _trim_trailing($out) {
  while (@$out) {
    $out->[-1] =~ s/[ \t]+\z//;
    last if length $out->[-1];
    pop @$out;
  }
}

# Whether $next, followed by the rest of the current line from @$rest,
# fits in $width columns; with $must_be_flat, never if a group in it must
# break. Stops at the first line that is broken anyway,
# unless that line asks for the line after it to be measured, too.
sub _fits($next, $rest, $width, $layout, $must_be_flat = !!0) {
  my @todo = ($next);
  my $rest_idx = @$rest;
  while ($width >= 0) {
    if (!@todo) {
      return !!1 if $rest_idx == 0;
      push @todo, $rest->[--$rest_idx];
      next;
    }
    my ($ind, $mode, $d) = @{pop @todo};
    if (!ref $d) {
      my $nl = index $d, "\n";
      return !!1 if $nl >= 0 && $nl <= $width;
      $width -= length $d;
      next;
    }
    if (ref $d eq 'ARRAY') {
      push @todo, [$ind, $mode, $_] for reverse @$d;
      next;
    }
    my $t = $d->{t};
    if ($t eq 'indent') {
      push @todo, [$ind + STEP, $mode, $d->{c}];
    } elsif ($t eq 'group') {
      return !!0 if $must_be_flat && $d->{brk};
      push @todo, [$ind, $d->{brk} ? BREAK : $mode, $d->{c}];
    } elsif ($t eq 'cgroup') {
      return !!0 if $must_be_flat && $d->{brk};
      my $m = $d->{brk} ? BREAK : $mode;
      push @todo, [$ind, $m, $m == BREAK ? $d->{states}[-1] : $d->{states}[0]];
    } elsif ($t eq 'fill') {
      my $parts = $d->{parts};
      push @todo, [$ind, $mode, $parts->[$_]]
        for reverse(($d->{from} // 0) .. $#$parts);
    } elsif ($t eq 'if_break') {
      my $m = defined $d->{group}
        ? $layout->{modes}{$d->{group}} // FLAT
        : $mode;
      push @todo, [$ind, $mode, $m == BREAK ? $d->{brk} : $d->{flat}];
    } elsif ($t eq 'line' && ($mode == BREAK || $d->{hard})) {
      return !!1 if !$d->{measured};
      $width = $layout->{width} - $ind;
    } elsif ($t eq 'line') {
      $width-- if !$d->{soft};
    }
  }
  return !!0;
}

# A group containing a forced break (hardline, broken group) can never be
# flat; marking it up front keeps _fits from considering it.
sub _propagate_breaks($doc) {
  # Documents nest as deep as the code does: long chains go deep
  no warnings 'recursion';
  my %seen;
  my $walk;
  $walk = sub ($d) {
    return !!0 if !ref $d;
    return $seen{$d} if exists $seen{$d};
    my $brk = !!0;
    if (ref $d eq 'ARRAY') {
      for (@$d) {
        $brk = !!1 if $walk->($_);
      }
    } else {
      my $t = $d->{t};
      if ($t eq 'break_parent') {
        $brk = !!1;
      } elsif ($t eq 'group') {
        $d->{brk} = !!1 if $walk->($d->{c});
        $brk = $d->{brk};
      } elsif ($t eq 'cgroup') {
        # Never marked broken from inside: the alternatives exist precisely
        # to choose among layouts whose parts break. But what holds it
        # breaks when even the first alternative must, as Prettier's
        # arguments and member chains add a breakParent then.
        my ($first, @rest) = @{$d->{states}};
        $brk = $walk->($first);
        $walk->($_) for @rest;
      } elsif ($t eq 'if_break') {
        my $b = $walk->($d->{brk});
        my $f = $walk->($d->{flat});
        $brk = $b || $f;
      } elsif ($t eq 'indent') {
        $brk = $walk->($d->{c});
      } elsif ($t eq 'fill') {
        for (@{$d->{parts}}) {
          $brk = !!1 if $walk->($_);
        }
      } elsif ($t eq 'line_suffix') {
        $walk->($d->{c});
      }
    }
    return $seen{$d} = $brk;
  };
  $walk->($doc);
  undef $walk;
  return;
}

1;
