package Perlier::Formatter;
use v5.36;

# Turns a tree-sitter-perl syntax tree into a Perlier::Doc. Every rule
# here only decides *where* a layout may break; whether it does is up to
# Perlier::Printer.
#
# Safety first: whatever this module does not understand is printed from
# the source, either token by token with the original spacing (generic
# printing) or as the original text of the whole statement (verbatim).

use Perlier::Doc qw(:all);

# Printers that place comments among their children themselves. Any other
# node with a comment as a direct child is printed generically, which
# keeps the comment where it was relative to its neighbours.
my %COMMENT_AWARE = map { $_ => 1 } qw(
  source_file block function_call_expression method_call_expression
  anonymous_array_expression anonymous_hash_expression
  parenthesized_expression signature
);

# Leaves of the syntax that are printed exactly as written: their insides
# are whitespace-significant or not understood by the grammar at all.
my %VERBATIM = map { $_ => 1 } qw(
  comment pod string_literal interpolated_string_literal quoted_word_list
  match_regexp substitution_regexp quoted_regexp transliteration_expression
  command_string heredoc_token heredoc_content data_section number
  version prototype attrlist ERROR
);

my %HUGGABLE = map { $_ => 1 } qw(
  anonymous_subroutine_expression anonymous_hash_expression
  anonymous_array_expression
);

# Operators that chain into one flat group, by precedence level: a && b
# && c breaks as one, a && b || c keeps the && part as a nested group.
my %PRECEDENCE = (
  (map { $_ => 1 } qw(or xor)),
  and => 2,
  (map { $_ => 3 } ('||', '//')),
  '&&' => 4,
  (map { $_ => 5 } qw(| ^)),
  '&' => 6,
  (map { $_ => 7 } qw(== != <=> eq ne cmp ~~)),
  (map { $_ => 8 } qw(< > <= >= lt gt le ge)),
  (map { $_ => 9 } qw(<< >>)),
  (map { $_ => 10 } qw(+ - .)),
  (map { $_ => 11 } qw(* / % x)),
  (map { $_ => 12 } qw(=~ !~)),
  '**' => 13,
  (map { $_ => 2.5 } qw(.. ...)),
);

my %STATEMENTS = map { $_ => 1 } qw(source_file block);

sub new ($class, %opt) {
  return bless { src => $opt{src}, verbatim => [] }, $class;
}

# Regions left as written, for the report: [reason, first row, last row].
sub verbatim_regions ($self) { return @{ $self->{verbatim} } }

sub format_tree ($self, $root) {
  my $doc = eval { [$self->statements($root), hardline()] };
  return $doc if $doc;
  my $err = $@;
  die $err if ref $err ne 'HASH';
  # Not even the statements of the file could be told apart.
  $self->{verbatim} = [[$err->{unformattable}, 1, $root->end_row + 1]];
  return $self->{src};
}

# --- dispatch -------------------------------------------------------------

my %PRINTER;

sub fmt ($self, $n) {
  my $type = $n->type;
  return $n->text if !$n->is_named;
  if ($type eq 'pod' || $type eq 'heredoc_content' || $type eq 'data_section') {
    die { unformattable => "$type inside an expression" };
  }
  return $self->leaf_text($n) if $VERBATIM{$type} || !$n->child_count;
  # Some nodes own text outside their children (-bareword): keep whole.
  return $self->leaf_text($n) if !$self->children_cover($n);
  my $printer = $PRINTER{$type};
  if ($printer && !$COMMENT_AWARE{$type} && grep { $_->type eq 'comment' } $n->child_nodes) {
    $printer = undef;
  }
  return $printer ? $printer->($self, $n) : $self->generic($n);
}

sub leaf_text ($self, $n) {
  if ($n->type eq 'ERROR' || $n->is_missing) {
    die { unformattable => 'parse error' };
  }
  return $n->text;
}

# Children in source order, with the original text in between.
sub kids ($n) { return $n->child_nodes }

sub is_tok ($n, $text) { return !$n->is_named && $n->text eq $text }

sub last_row ($n) {
  # A node ending with its newline ends on the row before.
  my $row = $n->end_row;
  return $row > $n->start_row && $n->end_column == 0 ? $row - 1 : $row;
}

sub children_cover ($self, $n) {
  my $at = $n->start_char;
  for my $k ($n->child_nodes) {
    return !!0 if substr($self->{src}, $at, $k->start_char - $at) =~ /\S/;
    $at = $k->end_char;
  }
  return substr($self->{src}, $at, $n->end_char - $at) !~ /\S/;
}

sub gap ($self, $a, $b) {
  return substr $self->{src}, $a->end_char, $b->start_char - $a->end_char;
}

# --- generic printing ------------------------------------------------------

# Token by token: one space where the source had any whitespace, none
# where it had none. Never changes how Perl tokenizes the code.
sub generic ($self, $n) {
  my @kids = kids($n);
  return $self->leaf_text($n) if !@kids;
  my @out;
  my $prev;
  for my $k (@kids) {
    if ($prev) {
      if ($prev->type eq 'comment') { push @out, hardline() }
      elsif ($k->type eq 'comment') {
        push @out, $k->start_row == last_row($prev) ? ' ' : hardline();
      }
      elsif ($k->type eq 'block' || is_tok($prev, ',')) { push @out, ' ' }
      elsif (length $self->gap($prev, $k)) { push @out, ' ' }
    }
    push @out, $k->type eq 'block'
      ? $self->block($k, $n->type =~ /_statement\z/ ? 'always' : 'flat_keep')
      : $self->fmt($k);
    $prev = $k;
  }
  return \@out;
}

# Original text of a node (or of a range of nodes). Re-indented when no
# multi-line literal lies within, else kept byte for byte.
sub verbatim ($self, $first, $last = $first, $reason = 'verbatim') {
  my $text = substr $self->{src}, $first->start_char,
    $last->end_char - $first->start_char;
  $text =~ s/\n\z//;
  push @{ $self->{verbatim} }, [$reason, $first->start_row + 1, last_row($last) + 1];
  return $text if $text !~ /\n/;
  my $multiline_literal = !!0;
  for my $node ($first == $last ? ($first) : ($first->parent)) {
    $multiline_literal = 1 if _has_multiline_literal($node, $first, $last);
  }
  return $text if $multiline_literal;

  my @lines = split /\n/, $text, -1;
  my $col = $first->start_column;
  for my $l (@lines[1 .. $#lines]) {
    my ($lead) = $l =~ /^( *)/;
    my $cut = length $lead < $col ? length $lead : $col;
    $l = substr $l, $cut;
  }
  return join_docs(hardline(), @lines);
}

sub _has_multiline_literal ($node, $first, $last) {
  my @todo = ($node);
  while (my $n = shift @todo) {
    next if $n->end_char <= $first->start_char || $n->start_char >= $last->end_char;
    my $t = $n->type;
    return !!1
      if ($VERBATIM{$t} || $t =~ /string|regexp|heredoc|pod/)
      && $t ne 'comment'
      && $n->start_row != $n->end_row;
    push @todo, $n->child_nodes;
  }
  return !!0;
}

# --- statements ------------------------------------------------------------

sub _heredoc_balance ($n) {
  my ($tokens, $bodies) = (0, 0);
  my @todo = ($n);
  while (my $x = shift @todo) {
    my $t = $x->type;
    $tokens++ if $t eq 'heredoc_token';
    $bodies++ if $t eq 'heredoc_content';
    push @todo, $x->child_nodes;
  }
  return ($tokens, $bodies);
}

# Statement lists of a file or block: one statement per line, at most one
# blank line kept between them, comments attached to the line they were on.
sub statements ($self, $n) {
  my @kids = kids($n);
  if ($n->type ne 'source_file') {
    shift @kids if @kids && is_tok($kids[0], '{');
    pop @kids if @kids && $kids[-1]->type eq '}';
  }
  my @items;    # { doc, first, last, kind }
  my $ignore_next = !!0;
  my $i = 0;
  while ($i < @kids) {
    my $k = $kids[$i++];
    my $type = $k->type;

    if (is_tok($k, ';')) {
      if (@items && $items[-1]{kind} eq 'stmt') {
        push @{ $items[-1]{doc} }, ';';
        $items[-1]{semi} = 1;
        $items[-1]{last} = $k;
        next;
      }
      push @items, { doc => [';'], first => $k, last => $k, kind => 'stmt', semi => 1 };
      next;
    }
    if ($type eq 'comment') {
      my $prev = $items[-1];
      if ($prev && $k->start_row == last_row($prev->{last}) && $prev->{kind} ne 'pod') {
        push @{ $prev->{doc} }, line_suffix(' ' . $k->text);
        $prev->{last} = $k;
      }
      else {
        push @items, { doc => [$k->text], first => $k, last => $k, kind => 'comment' };
      }
      $ignore_next = 1 if $k->text =~ /^#\s*perlier-ignore\b/;
      next;
    }
    if ($type eq 'pod') {
      push @items, { doc => [$self->verbatim($k, $k, 'pod')], first => $k, last => $k, kind => 'pod' };
      next;
    }
    if ($type eq 'eof_marker') {
      # __END__ / __DATA__: everything after it is data.
      my $rest = substr $self->{src}, $k->start_char;
      $rest =~ s/\n\z//;
      push @{ $self->{verbatim} }, ['__END__', $k->start_row + 1, $k->tree->root_node->end_row + 1];
      push @items, { doc => [$rest], first => $k, last => $k, kind => 'pod' };
      last;
    }
    if ($type eq 'ERROR' || $k->is_missing) {
      # The fragment the grammar gave up on mostly continues the statement
      # before it: both stay as written, the rest of the block is formatted.
      my $first = $k;
      if (@items && $items[-1]{kind} eq 'stmt') {
        $first = (pop @items)->{first};
        # what was recorded inside it is superseded
        @{ $self->{verbatim} } = grep { $_->[1] <= $first->start_row } @{ $self->{verbatim} };
      }
      push @items, {
        doc => [$self->verbatim($first, $k, 'parse error')],
        first => $first, last => $k, kind => 'stmt', semi => !!1,
      };
      next;
    }

    # A heredoc's body follows the line of its statement: the statement
    # and the bodies after it stay exactly as written.
    my ($tokens, $bodies) = _heredoc_balance($k);
    if ($tokens > $bodies) {
      my $last = $k;
      my $pending = $tokens - $bodies;
      while ($pending && $i < @kids) {
        $last = $kids[$i++];
        $pending-- if $last->type eq 'heredoc_content';
      }
      push @items, {
        doc   => [$self->verbatim($k, $last, 'heredoc')],
        first => $k, last => $last, kind => 'stmt', semi => !!1,
      };
      $ignore_next = !!0;
      next;
    }

    my $doc;
    if ($ignore_next) {
      $doc = $self->verbatim($k, $k, 'perlier-ignore');
      $ignore_next = !!0;
    }
    else {
      $doc = eval { $self->fmt($k) };
      if (!defined $doc) {
        my $err = $@;
        die $err if ref $err ne 'HASH';
        $doc = $self->verbatim($k, $k, $err->{unformattable});
      }
    }
    push @items, {
      doc => [$doc], first => $k, last => $k, kind => 'stmt',
      semi => $type ne 'expression_statement',
    };
  }

  my @out;
  my $prev;
  for my $it (@items) {
    if ($prev) {
      push @out, $it->{kind} eq 'pod' ? literalline() : hardline();
      if ($it->{first}->start_row > last_row($prev->{last}) + 1) {
        push @out, $it->{kind} eq 'pod' ? literalline() : hardline();
      }
    }
    elsif ($it->{kind} eq 'pod') {
      push @out, literalline();
    }
    # Every expression statement ends with a semicolon.
    if ($it->{kind} eq 'stmt' && !$it->{semi}) {
      my ($head, @rest) = @{ $it->{doc} };
      $it->{doc} = [$head, ';', @rest];
    }
    push @out, $it->{doc};
    $prev = $it;
  }
  return \@out;
}

# Blocks of statements. 'always': broken even with one statement (sub
# bodies, if/for/while, ...). 'flat_ok': one statement may stay on one line
# (anonymous subs, map/grep/sort, do/eval); its semicolon then follows the
# layout. 'flat_keep' is 'flat_ok' with the semicolon kept as written: in
# map/grep a block guessed as an expression would change meaning.
sub block ($self, $n, $mode, %opt) {
  my @kids = kids($n);
  if (grep { $_->is_missing } @kids) {
    die { unformattable => 'parse error' };
  }
  my @inner = grep { !is_tok($_, '{') && !($_->type eq '}' && !$_->is_named) } @kids;
  return '{}' if !@inner;

  my @stmts = grep { $_->is_named } @inner;
  my $one = @stmts == 1 && $stmts[0]->type eq 'expression_statement'
    && !grep { $_->type eq 'comment' } @inner;
  if ($mode ne 'always' && $one && !$opt{break}) {
    my $semi = grep { is_tok($_, ';') } @inner;
    my $stmt = $self->fmt($stmts[0]);
    my $end = $mode eq 'flat_keep' ? ($semi ? ';' : '') : if_break(';', '');
    return group(['{', indent([line(), $stmt, $end]), line(), '}']);
  }
  my $body = $self->statements($n);
  return group(['{', indent([hardline(), $body]), hardline(), '}'], break => !!1);
}

$PRINTER{block} = sub ($self, $n) { $self->block($n, 'always') };
$PRINTER{block_statement} = sub ($self, $n) { $self->block($n, 'always') };

# --- lists -------------------------------------------------------------------

# Splits list children into items at commas; `=>` keeps key and value in
# one item. Comments go before the next item (own line) or after the
# previous one (same line).
sub list_items ($self, @nodes) {
  @nodes = map { $_->type eq 'list_expression' ? kids($_) : $_ } @nodes;
  my @items;
  my $cur;
  my $last_tok;
  my @leading;
  my $trailing_comma = !!0;
  my $prev;
  my $blank = !!0;
  for my $k (@nodes) {
    # A blank line before an item (or its comments) is kept, as in Prettier.
    $blank = 1 if $prev && !$cur && !@leading && $k->start_row > last_row($prev) + 1;
    $prev = $k;
    if (is_tok($k, ',')) {
      if ($cur) { push @items, $cur; $cur = undef }
      $trailing_comma = 1;
      $last_tok = $k;
      next;
    }
    if (is_tok($k, '=>')) {
      die { unformattable => 'list with empty element' } if !$cur;
      push @{ $cur->{parts} }, undef;
      $last_tok = $k;
      next;
    }
    if ($k->type eq 'comment') {
      my $same_line = $last_tok && $k->start_row == last_row($last_tok);
      if ($same_line && !$cur && @items) {
        push @{ $items[-1]{trailing} }, $k->text;
      }
      elsif ($same_line && $cur && defined $cur->{parts}[-1]) {
        push @{ $cur->{trailing} }, $k->text;
      }
      elsif ($cur) {
        die { unformattable => 'comment inside a list element' };
      }
      else {
        push @leading, $k->text;
      }
      next;
    }
    $trailing_comma = !!0;
    if ($cur && defined $cur->{parts}[-1]) {
      die { unformattable => 'list elements without separator' };
    }
    if (!$cur) {
      $cur = { parts => [undef], leading => [splice @leading], trailing => [], blank => $blank };
      $blank = !!0;
    }
    $cur->{parts}[-1] = $k;
    $last_tok = $k;
  }
  push @items, $cur if $cur;
  if (@items && grep { !defined } @{ $items[-1]{parts} }) {
    die { unformattable => 'list ends with =>' };
  }
  return { items => \@items, dangling => \@leading, trailing_comma => $trailing_comma };
}

sub item_doc ($self, $item, $expand_last = !!0) {
  my @parts = @{ $item->{parts} };
  # Hugged, only the last part may break: `KEY => sub {` stays on one line.
  my @docs = map { $expand_last ? flat_doc($self->fmt($_)) : $self->fmt($_) } @parts[0 .. $#parts - 1];
  push @docs, $expand_last ? $self->expanded($parts[-1]) : $self->fmt($parts[-1]);
  return join_docs(' => ', @docs);
}

# A huggable node printed in its broken form, for "last argument
# expansion": foo($x, sub {\n ...\n}) instead of breaking every argument.
sub expanded ($self, $n) {
  return $self->anon_sub($n, break => 1) if $n->type eq 'anonymous_subroutine_expression';
  return $self->delimited($n, break => 1);
}

sub _huggable_item ($item) {
  my $last = $item->{parts}[-1];
  return !!0 if !$HUGGABLE{ $last->type };
  # [] and {} have nothing to expand
  return $last->type eq 'anonymous_subroutine_expression' || $last->child_count > 2;
}

my %BARE_LIST = map { $_ => 1 } qw(
  map_grep_expression sort_expression ambiguous_function_call_expression
  return_expression list_expression
);

sub _ends_in_bare_list ($n) {
  while ($n) {
    return !!1 if $BARE_LIST{ $n->type };
    my @kids = kids($n);
    $n = $kids[-1];
  }
  return !!0;
}

# open + items + close, Prettier style: flat if it fits, else one item
# per line with a trailing comma.
sub list_doc ($self, $open, $close, $nodes, %opt) {
  my $l = $self->list_items(@$nodes);
  my @items = @{ $l->{items} };
  my @dangling = @{ $l->{dangling} };
  return "$open$close" if !@items && !@dangling;

  my $comments = @dangling || grep { @{ $_->{leading} } || @{ $_->{trailing} } } @items;
  # A comma after `map {...} @x` would join map's list, not ours
  my $trailing = $opt{trailing_comma} && @items && !_ends_in_bare_list($items[-1]{parts}[-1]) ? if_break(',') : '';
  my $pad = $opt{spaced} ? line() : softline();

  my @docs = map { $self->item_doc($_) } @items;
  my @body;
  for my $i (0 .. $#items) {
    push @body, softline() if $i && $items[$i]{blank};
    push @body, map { [$_, hardline()] } @{ $items[$i]{leading} };
    push @body, $docs[$i];
    push @body, $i < $#items ? ',' : $trailing;
    push @body, map { (line_suffix(" $_"), break_parent()) } @{ $items[$i]{trailing} };
    push @body, line() if $i < $#items;
  }
  push @body, map { [hardline(), $_] } @dangling;
  my $broken = group([$open, indent([$pad, @body]), $pad, $close], break => !!$opt{break});

  return $broken if $comments || !$opt{hug} || $opt{break} || !_huggable_item($items[-1]);
  return $broken if grep { will_break($_) } @docs[0 .. $#docs - 1];

  my $sp = $opt{spaced} ? ' ' : '';
  my @init = map { ($_, ', ') } @docs[0 .. $#docs - 1];
  my $hugged = $self->item_doc($items[-1], !!1);
  return conditional_group(
    [$open, $sp, @init, $docs[-1], $sp, $close],
    [$open, $sp, @init, group($hugged, break => !!1), $sp, $close],
    group([$open, indent([$pad, @body]), $pad, $close], break => !!1),
  );
}

# A list without delimiters, after a function name or `use Module`:
#   die 'x', $y;   has name => sub { ... };
# Broken, the first item stays with the name and the others follow one per
# line, without a trailing comma (no closing delimiter to put it before).
# A single item never moves away from the name: it breaks itself.
sub bare_list_doc ($self, $head, $nodes) {
  my $l = $self->list_items(@$nodes);
  my @items = @{ $l->{items} };
  die { unformattable => 'comment in a list without parentheses' }
    if @{ $l->{dangling} } || grep { @{ $_->{leading} } || @{ $_->{trailing} } } @items;
  return $head if !@items;
  my $sep = length $head ? ' ' : '';
  my @docs = map { $self->item_doc($_) } @items;
  my $tail = '';
  my ($first, @others) = @docs;
  my $broken = sub (%opt) {
    return [$head, $sep, $first, $tail] if !@others;
    return group([$head, $sep, $first, indent([map { (',', line(), $_) } @others]), $tail], %opt);
  };
  return $broken->() if !_huggable_item($items[-1]);
  return $broken->() if grep { will_break($_) } @docs[0 .. $#docs - 1];
  my @init = map { ($_, ', ') } @docs[0 .. $#docs - 1];
  return conditional_group(
    [$head, $sep, @init, $docs[-1], $tail],
    [$head, $sep, @init, group($self->item_doc($items[-1], !!1), break => !!1), $tail],
    $broken->(break => !!1),
  );
}

# Children strictly between the first $open and the last $close token.
sub inside ($n, $open, $close) {
  my @kids = kids($n);
  my ($from) = grep { is_tok($kids[$_], $open) } 0 .. $#kids;
  my ($to) = grep { is_tok($kids[$_], $close) } reverse 0 .. $#kids;
  return if !defined $from || !defined $to || $to <= $from;
  return @kids[$from + 1 .. $to - 1];
}

sub delimited ($self, $n, %opt) {
  my ($open, $close, %style) = $n->type eq 'anonymous_hash_expression'
    ? ('{', '}', spaced => 1)
    : ('[', ']');
  my @kids = kids($n);
  my $prefix = '';
  # `+{` and friends: keep whatever precedes the delimiter
  while (@kids && !is_tok($kids[0], $open)) { $prefix .= shift(@kids)->text }
  my @inner = inside($n, $open, $close);
  return [$prefix, $self->list_doc($open, $close, \@inner, %style, trailing_comma => 1, %opt)];
}

$PRINTER{anonymous_array_expression} = sub ($self, $n) { $self->delimited($n) };
$PRINTER{anonymous_hash_expression}  = sub ($self, $n) { $self->delimited($n) };

$PRINTER{parenthesized_expression} = sub ($self, $n) {
  my @inner = inside($n, '(', ')');
  my $is_list = grep { $_->type eq 'list_expression' } @inner;
  return $self->list_doc('(', ')', \@inner, trailing_comma => $is_list, hug => 1);
};

$PRINTER{signature} = sub ($self, $n) {
  return $self->list_doc('(', ')', [inside($n, '(', ')')], trailing_comma => 1);
};

# --- calls -------------------------------------------------------------------

sub _args ($self, $n) {
  my @inner = inside($n, '(', ')');
  return $self->list_doc('(', ')', \@inner, trailing_comma => 1, hug => 1);
}

$PRINTER{function_call_expression} = sub ($self, $n) {
  my @kids = kids($n);
  return $self->generic($n) if !grep { is_tok($_, '(') } @kids;
  my @head;
  push @head, shift @kids while @kids && !is_tok($kids[0], '(');
  die { unformattable => 'comment in call head' } if grep { $_->type eq 'comment' } @head;
  return [(map { $self->generic_or_text($_) } @head), $self->_args($n)];
};

sub generic_or_text ($self, $n) {
  return $n->child_count ? $self->generic($n) : $n->text;
}

# `name LIST` without parentheses (print, die, push, has, ...).
$PRINTER{ambiguous_function_call_expression} = sub ($self, $n) {
  my @kids = kids($n);
  return $self->generic($n) if grep { $_->type eq 'indirect_object' } @kids;
  my $name = shift @kids;
  return $self->bare_list_doc($self->generic_or_text($name), \@kids);
};

# Method chains. Up to two calls (three after a short receiver such as
# $self or a class name) stay on one line; longer chains that do not fit
# put each ->call on its own line.
$PRINTER{method_call_expression} = sub ($self, $n) {
  my @segs;
  my $head = $n;
  while ($head->type eq 'method_call_expression') {
    my @kids = kids($head);
    return $self->generic($n) if grep { $_->type eq 'comment' } @kids;
    my $inv = shift @kids;
    my $arrow = shift @kids;
    my $method = shift @kids;
    my $seg = ['->', $self->generic_or_text($method)];
    push @$seg, $self->_args($head) if @kids;
    unshift @segs, { doc => $seg, args => [inside($head, '(', ')')] };
    $head = $inv;
  }
  my $head_doc = $self->fmt($head);
  my $short = ($head->type eq 'scalar' && length($head->text) <= 5)
    || $head->type =~ /^(?:bareword|package|function)$/;
  my $cutoff = $short ? 3 : 2;
  my @seg_docs = map { $_->{doc} } @segs;
  my $one_line = [$head_doc, @seg_docs];
  return group($one_line) if @segs <= $cutoff;

  my @rest = @seg_docs;
  my @merged = $short ? (shift @rest) : ();
  my $expanded = [$head_doc, @merged, indent([hardline(), join_docs(hardline(), @rest)])];
  my $complex_args = grep {
    grep { $HUGGABLE{ $_->type } || $_->type eq 'list_expression' && grep { $HUGGABLE{ $_->type } } kids($_) }
      @{ $_->{args} }
  } @segs;
  return group($expanded) if $complex_args;
  return conditional_group($one_line, $expanded);
};

# --- operators -------------------------------------------------------------

sub _operator ($n) {
  my ($op) = grep { !$_->is_named } kids($n);
  return $op ? $op->text : '';
}

sub _flatten_binary ($self, $n, $level, $out) {
  my @kids = kids($n);
  die { unformattable => 'binary operator with comment' } if grep { $_->type eq 'comment' } @kids;
  my ($l, $op, $r) = @kids;
  if (($l->type eq 'binary_expression' || $l->type eq 'lowprec_logical_expression')
    && ($PRECEDENCE{ _operator($l) } // -1) == $level) {
    $self->_flatten_binary($l, $level, $out);
  }
  else {
    push @$out, $self->fmt($l);
  }
  push @$out, $op->text, $self->fmt($r);
}

# a && b && c: one group, broken after each operator.
sub binary ($self, $n) {
  my @kids = kids($n);
  return $self->generic($n) if @kids != 3;
  my $op = $kids[1]->text;
  my $level = $PRECEDENCE{$op};
  return $self->generic($n) if !defined $level;
  my @flat;
  $self->_flatten_binary($n, $level, \@flat);
  my $first = shift @flat;
  # eval { ... } or do { ... }: the block ends its line anyway
  if (@flat == 2 && $kids[0]->type =~ /^(?:eval|do)_expression$/ && will_break($first)) {
    return [$first, " $flat[0] ", $flat[1]];
  }
  my @rest;
  while (@flat) {
    my ($o, $operand) = splice @flat, 0, 2;
    push @rest, " $o", line(), $operand;
  }
  my $parent = $n->parent;
  my $no_indent = $parent && $parent->type =~ /^(?:assignment_expression|conditional_statement|elsif|loop_statement)$/;
  return group([$first, $no_indent ? @rest : indent(\@rest)]);
}

$PRINTER{binary_expression}          = \&binary;
$PRINTER{lowprec_logical_expression} = \&binary;
$PRINTER{equality_expression}        = \&binary;
$PRINTER{relational_expression}      = \&binary;

my %BREAKS_ITSELF = map { $_ => 1 } qw(
  anonymous_hash_expression anonymous_array_expression
  anonymous_subroutine_expression function_call_expression
  method_call_expression parenthesized_expression map_grep_expression
  sort_expression do_expression eval_expression
  ambiguous_function_call_expression string_literal
  interpolated_string_literal quoted_word_list
);

# lhs = rhs. Values that break in their own way (calls, literals) follow
# the operator; anything else moves below it when it does not fit.
$PRINTER{assignment_expression} = sub ($self, $n) {
  my @kids = kids($n);
  return $self->generic($n) if @kids != 3;
  my ($l, $op, $r) = @kids;
  # Prettier rarely breaks the left side; Perl's are short lists at most
  my $lhs = flat_doc($self->fmt($l));
  my $rhs = $self->fmt($r);
  if ($BREAKS_ITSELF{ $r->type }) {
    # Prettier's "fluid" layout: break after the operator only if not even
    # the first line of the value fits beside it.
    my $id = group_id();
    return group([
      $lhs, ' ', $op->text, group(indent(line()), id => $id), indent_if_break($rhs, $id),
    ]);
  }
  return group([$lhs, ' ', $op->text, group(indent([line(), $rhs]))]);
};

$PRINTER{conditional_expression} = sub ($self, $n) {
  my @kids = kids($n);
  return $self->generic($n) if @kids != 5;
  my ($c, undef, $a, undef, $b) = @kids;
  return group([
    $self->fmt($c),
    indent([line(), '? ', $self->fmt($a), line(), ': ', $self->fmt($b)]),
  ]);
};

# EXPR if COND: the modifier moves to the next line when it does not fit.
sub postfix ($self, $n) {
  my @kids = kids($n);
  return $self->generic($n) if @kids != 3;
  my ($e, $kw, $c) = @kids;
  my $expr = $self->fmt($e);
  # foo(sub {\n ...\n}) if COND: the modifier follows the closing line
  return [$expr, ' ', $kw->text, ' ', $self->fmt($c)] if will_break($expr);
  return group([$expr, indent([line(), $kw->text, ' ', $self->fmt($c)])]);
}
$PRINTER{postfix_conditional_expression} = \&postfix;
$PRINTER{postfix_loop_expression}        = \&postfix;
$PRINTER{postfix_for_expression}         = \&postfix;

$PRINTER{return_expression} = sub ($self, $n) {
  my @kids = kids($n);
  return 'return' if @kids == 1;
  return $self->bare_list_doc('return', [@kids[1 .. $#kids]]) if @kids >= 2;
};

$PRINTER{expression_statement} = sub ($self, $n) {
  return [map { $self->fmt($_) } kids($n)];
};

# --- declarations and control flow -----------------------------------------

# Signature (or prototype) and attributes after `sub`/`sub NAME`.
sub _sub_parts ($self, $n, $mode, %opt) {
  my @out;
  for my $k (kids($n)) {
    my $t = $k->type;
    if    ($t eq 'block')     { push @out, ' ', $self->block($k, $mode, %opt) }
    elsif ($t eq 'signature') {
      # A hugged sub keeps its signature on the line, like Prettier's
      # parameters of a hugged function: if it does not fit, nothing is hugged.
      push @out, ' ', $opt{break} ? flat_doc($self->fmt($k)) : $self->fmt($k);
    }
    elsif (is_tok($k, 'sub')) { push @out, 'sub' }
    elsif (is_tok($k, ':'))   { push @out, ' :' }
    elsif ($t eq 'attrlist')  { push @out, $k->text }
    else                      { push @out, ' ', $self->fmt($k) }
  }
  return \@out;
}

sub anon_sub ($self, $n, %opt) { return $self->_sub_parts($n, 'flat_ok', %opt) }

$PRINTER{anonymous_subroutine_expression} = sub ($self, $n) { $self->anon_sub($n) };
$PRINTER{subroutine_declaration_statement} = sub ($self, $n) {
  return $self->_sub_parts($n, 'always');
};

# if/unless/elsif/else: `} elsif (...) {` and `} else {` cuddled.
sub _conditional ($self, $n) {
  my @out;
  my @kids = kids($n);
  while (my $k = shift @kids) {
    my $t = $k->type;
    if (is_tok($k, '(')) {
      my @cond;
      push @cond, shift @kids while @kids && !is_tok($kids[0], ')');
      shift @kids;
      die { unformattable => 'condition' } if @cond != 1;
      push @out, ' ', group(['(', indent([softline(), $self->fmt($cond[0])]), softline(), ')']);
    }
    elsif ($t eq 'block')            { push @out, ' ', $self->block($k, 'always') }
    elsif ($k->is_named && ($t eq 'elsif' || $t eq 'else')) { push @out, ' ', $self->_conditional($k) }
    elsif (!$k->is_named)           { push @out, $k->text }
    else                            { die { unformattable => "unexpected $t in if" } }
  }
  return \@out;
}
$PRINTER{conditional_statement} = \&_conditional;
$PRINTER{elsif}                 = \&_conditional;
$PRINTER{else}                  = \&_conditional;

$PRINTER{loop_statement} = \&_conditional;

$PRINTER{map_grep_expression} = sub ($self, $n) {
  my @kids = kids($n);
  my ($block) = grep { $_->type eq 'block' } @kids;
  return $self->generic($n) if !$block || $kids[1]->type ne 'block';
  my $kw = shift @kids;
  shift @kids;
  return group([$kw->text, ' ', $self->block($block, 'flat_keep')]) if !@kids;
  my $rest = $self->bare_list_doc('', \@kids);
  return group([$kw->text, ' ', $self->block($block, 'flat_keep'), ' ', $rest]);
};
$PRINTER{sort_expression} = $PRINTER{map_grep_expression};

sub _kw_block ($self, $n) {
  my @kids = kids($n);
  return $self->generic($n) if @kids != 2 || $kids[1]->type ne 'block';
  return [$kids[0]->text, ' ', $self->block($kids[1], 'flat_ok')];
}
$PRINTER{do_expression}   = \&_kw_block;
$PRINTER{eval_expression} = \&_kw_block;

$PRINTER{use_statement} = sub ($self, $n) {
  my @kids = kids($n);
  my @head;
  push @head, shift @kids while @kids && $kids[0]->type ne 'list_expression'
    && !is_tok($kids[0], ';');
  my @list = grep { !is_tok($_, ';') } @kids;
  my $head = join ' ', map { $_->text } @head;
  return [$head, ';'] if !@list;
  return [$self->bare_list_doc($head, \@list), ';'];
};

1;
