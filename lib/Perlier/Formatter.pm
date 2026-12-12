package Perlier::Formatter;
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);

# Turns a tree-sitter-perl syntax tree into a Perlier::Doc. Every rule
# here only decides *where* a layout may break; whether it does is up to
# Perlier::Printer.
#
# Same code, same output: nodes without a rule of their own are printed
# token by token, spaced by the kinds of the tokens, never by the source
# (generic printing). Only what cannot be formatted safely (parse errors,
# heredocs, some comments) keeps the original text of its statement.

use Perlier::Doc qw(:all);
use Perlier::Format::Node qw(kids is_tok last_row inside);
use Perlier::Format::Literal qw(%VERBATIM);
use Perlier::Format::Call qw(%SHORT is_call short_receiver is_stage);
use Perlier::Format::Generic;
use Perlier::Format::Statements qw(heredoc_positions);
use Perlier::Format::Binary qw(return_value return_commented returned_by);
use Perlier::Format::List qw(huggable_item hugs_last block_like_braces);

# The rules for kinds of nodes, by topic; their methods are the formatter's
use parent -norequire, qw(
  Perlier::Format::Statements Perlier::Format::Generic Perlier::Format::Literal
  Perlier::Format::Call Perlier::Format::Binary Perlier::Format::List
);

# Printers that place comments among their children themselves. Any other
# node with a comment as a direct child is printed generically, which
# keeps the comment where it was relative to its neighbours.
my %COMMENT_AWARE = map { $_ => 1 } qw(
  source_file block block_statement function_call_expression
  func1op_call_expression postfix_conditional_expression postfix_loop_expression
  postfix_for_expression method_call_expression quoted_word_list
  anonymous_array_expression anonymous_hash_expression parenthesized_expression
  signature binary_expression lowprec_logical_expression equality_expression
  relational_expression return_expression
);

my %STATEMENTS = map { $_ => 1 } qw(source_file block);

# trailing_comma, bracket_spacing: Prettier's options of those names.
# keep: the statements to leave as written, by Perlier::Formatter::key.
sub new($class, %opt) {
  return bless {
    src => $opt{src},
    trailing_comma => $opt{trailing_comma} // !!1,
    bracket_spacing => $opt{bracket_spacing} // !!1,
    keep => $opt{keep} // {},
    verbatim => [],
  }, $class;
}

# The lines after __END__ or __DATA__, as written: perl reads them as data
sub data_section($self) {
  return $self->{data_section};
}

# Regions left as written, for the report: [reason, first row, last row].
sub verbatim_regions($self) {
  my %seen;
  return grep { !$seen{join ',', @$_}++ } @{$self->{verbatim}};
}

sub format_tree($self, $root) {
  $self->{heredocs} //= heredoc_positions($root);
  my $doc = eval { [$self->statements($root), hardline()] };
  return $doc if $doc;
  my $err = $@;
  die $err if ref $err ne 'HASH';
  # Not even the statements of the file could be told apart.
  $self->{verbatim} = [[$err->{unformattable}, 1, $root->end_row + 1]];
  delete $self->{data_section};
  return $self->{src};
}

# Some of the statements of $list (the file or a block), from its children
# @$kids on, as statements() prints them; undef if they cannot be told
# apart. $root is the tree's.
sub format_statements($self, $root, $list, $kids) {
  $self->{heredocs} //= heredoc_positions($root);
  my $doc = eval { $self->statements($list, kids => $kids) };
  return $doc if $doc;
  die $@ if ref $@ ne 'HASH';
  return undef;
}

# --- dispatch -------------------------------------------------------------

my %PRINTER = (
  Perlier::Format::Statements::printers(),
  Perlier::Format::Literal::printers(),
  Perlier::Format::Call::printers(),
  Perlier::Format::Binary::printers(),
  Perlier::Format::List::printers(),
);

# Alternative layouts format the same node again (a hugged last item, a
# list below its head): each node's doc is made once. Docs are values, so
# sharing them is safe; a refusal (die) is not cached and recurs.
sub fmt($self, $n) {
  return $n->text if !$n->is_named;
  my $key = $n->start_char . ':' . $n->end_char . ':' . $n->type;
  return $self->{memo}{$key} //= $self->_fmt($n);
}

sub _fmt($self, $n) {
  my $type = $n->type;
  if ($type eq 'pod' || $type eq 'heredoc_content' || $type eq 'data_section') {
    die { unformattable => "$type inside an expression" };
  }
  return $self->leaf_text($n) if $VERBATIM{$type} || !$n->child_count;
  # Some nodes own text outside their children (-bareword): keep whole.
  return $self->leaf_text($n) if !$n->children_cover;
  my $printer = $PRINTER{$type};
  if (
    $printer &&
    !$COMMENT_AWARE{$type} &&
    grep { $_->type eq 'comment' } $n->child_nodes
  ) {
    $printer = undef;
  }
  return $printer ? $printer->($self, $n) : $self->generic($n);
}

# Types printed by rules of their own, or as written
sub has_printer($type) {
  return !!($PRINTER{$type} || $VERBATIM{$type});
}

# A list without delimiters after its head (`die`, `use Module`, `map
# {...}`): head and items on one line if they fit, else one item per line,
# the first beside the head (a head alone on its line reads like a
# statement of its own), without a trailing comma: there is no closing
# delimiter. A single item breaks itself.
sub bare_list_doc($self, $head, $nodes, %opt) {
  my $l = $self->list_items(@$nodes);
  my @items = @{$l->{items}};
  die { unformattable => 'comment after a list without parentheses' }
    if @{$l->{dangling}};
  return $head if !@items;
  my @docs = map { $self->item_doc($_) } @items;
  return $self->_commented_bare_list($head, \@items, \@docs)
    if grep { @{$_->{leading}} || @{$_->{trailing}} } @items;
  # As Prettier's printArguments: an item before the last that must break
  # puts all items below the head
  my $forced = grep { will_break($_) } @docs;
  my $broken = sub (%opt) {
    my ($first, @rest) = @docs;
    return [$head, ' ', $first] if !@rest;
    my $beside = group(
      [
        $head,
        ' ',
        $first,
        ',',
        indent([line(), join_docs([',', line()], @rest)]),
      ],
      %opt,
    );
    return $beside
      if $SHORT{$items[0]{parts}[0]->type} || @{$items[0]{parts}} > 1;
    my $below = group(
      [$head, indent([line(), join_docs([',', line()], @docs)])],
      break => !!1,
    );
    # A first item that would break leaves the rest hanging below its
    # closing line: then all items go below the head
    return $below if will_break($first);
    my $first_beside = [
      $head,
      ' ',
      flat_doc($first),
      group(
        [',', indent([line(), join_docs([',', line()], @rest)])],
        break => !!1,
      ),
    ];
    # A later item that must break: as when it breaks for its length, which
    # rules out all on one line
    return conditional_group($first_beside, $below) if $forced;
    return conditional_group(
      [$head, ' ', join_docs(', ', @docs)],
      $first_beside,
      $below,
    );
  };
  # map {...} LIST with a block that breaks: the flat alternatives below
  # would measure only up to its first line break, so the list goes on its
  # closing line and breaks there on its own
  return _after_closing_line($head, @docs) if will_break($head);
  if (_leads_with_block(@items)) {
    # dies {...}, qr//: the block stays with its call; the rest goes below
    # it, unless the block itself does not fit
    my ($first, @rest) = @docs;
    # is_deeply { X->env }, {...}: the last argument expands as usual
    my @init = @rest[0 .. $#rest - 1];
    my @hug_last =
      huggable_item($items[-1]) &&
        !$self->breaks_before_hug([@items[1 .. $#items]], \@rest)
        ? [
          $head,
          ' ',
          flat_doc($first),
          (map { (', ', $_) } @init),
          ', ',
          group($self->item_doc($items[-1], !!1), break => !!1),
        ]
        : ();
    # One line measures only up to a forced break: it hides the rest
    my @one_line = grep({ will_break($_) } @rest)
      ? ()
      : [$head, ' ', join_docs(', ', @docs)];
    return conditional_group(
      @one_line,
      @hug_last,
      [
        $head,
        ' ',
        flat_doc($first),
        group(
          [
            ',',
            $opt{in_list}
              ? [line(), join_docs([',', line()], @rest)]
              : indent([line(), join_docs([',', line()], @rest)]),
          ],
          break => !!1,
        ),
      ],
      [
        $head,
        ' ',
        group($self->item_doc($items[0], !!1), break => !!1),
        map { (', ', $_) } @rest,
      ],
    );
  }
  if (_hugs_first(@items)) {
    my @tail = map { (', ', $_) } @docs[1 .. $#docs];
    return conditional_group(
      [$head, ' ', $docs[0], @tail],
      [$head, ' ', group($self->item_doc($items[0], !!1), break => !!1), @tail],
      $broken->(break => !!1),
    );
  }
  return $broken->() if !hugs_last(@items);
  return $broken->() if $self->breaks_before_hug(\@items, \@docs);
  my @init = map { ($_, ', ') } @docs[0 .. $#docs - 1];
  return conditional_group(
    [$head, ' ', @init, $docs[-1]],
    [$head, ' ', @init, group($self->item_doc($items[-1], !!1), break => !!1)],
    $broken->(break => !!1),
  );
}

# The grammar reads `like dies {...}, qr//` as dies({...}, qr//), but qr//
# is like's: dies {...} is one argument there, which Prettier would not hug
sub _leads_with_block(@items) {
  my $first = $items[0]{parts}[0];
  return (
    @items > 1 &&
    @{$items[0]{parts}} == 1 &&
    $first->type eq 'anonymous_hash_expression' &&
    block_like_braces([inside($first, '{', '}')])
  );
}

# bless {...}, $class: the first item expands, the short rest follows its
# closing brace, like Prettier's setTimeout(function () {...}, 500)
sub _hugs_first(@items) {
  return (
    @items > 1 &&
    @{$items[0]{parts}} == 1 &&
    huggable_item($items[0]) &&
    !grep { @{$_->{parts}} > 1 || !$SHORT{$_->{parts}[0]->type} } @items[1 ..
      $#items]
  );
}

# A stage's head (keyword and block or object) and the list it applies to.
sub _stage($self, $n) {
  my ($kw, $object, @rest) = kids($n);
  # `stderr_of {...}`, `print {$fh}`: the grammar reads the braces after a
  # name as an indirect object, which holds statements in the first
  my $doc =
    $object->type eq 'block' ||
      grep({ $_->type =~ /_statement$/ } kids($object))
      ? $self->block($object, 'flat_keep')
      : $self->generic($object);
  return ([$self->generic_or_text($kw), ' ', $doc], \@rest);
}

# Stages applied to one another (sum0 map {...} grep {...} @x) read like a
# call chain and break like one: one stage per line.
sub stages($self, $n) {
  my ($head, $rest) = $self->_stage($n);
  my @heads = ($head);
  while (@$rest == 1 && is_stage($rest->[0])) {
    (my $h, $rest) = $self->_stage($rest->[0]);
    push @heads, $h;
  }
  if (@heads == 1) {
    return $self->bare_list_doc($head, $rest) if will_break($head);
    # map {...} LIST that does not fit: the list below its block, one item
    # per line, like the list of a chain of stages
    my $l = $self->list_items(@$rest);
    return $self->bare_list_doc($head, $rest)
      if @{$l->{items}} < 2 ||
        @{$l->{dangling}} ||
        grep { @{$_->{leading}} || @{$_->{trailing}} } @{$l->{items}};
    my @docs = map { $self->item_doc($_) } @{$l->{items}};
    # When the block itself must break, as if it were written broken
    return conditional_group(
      [$head, ' ', join_docs(', ', @docs)],
      group(
        [flat_doc($head), indent([line(), join_docs([',', line()], @docs)])],
        break => !!1,
      ),
      _after_closing_line($head, @docs),
    );
  }
  # The list the chain starts from goes on a line of its own, too
  my $l = $self->list_items(@$rest);
  die { unformattable => 'comment in a list without parentheses' }
    if @{$l->{dangling}} ||
      grep { @{$_->{leading}} || @{$_->{trailing}} } @{$l->{items}};
  my @docs = map { $self->item_doc($_) } @{$l->{items}};
  push @heads, group(join_docs([',', line()], @docs)) if @docs;
  my ($first, @more) = @heads;
  return group([$first, indent([map { (line(), $_) } @more])]);
}

# Comments among the items: one item per line, the first beside the head
# unless a comment comes before it, as in a list in parentheses
sub _commented_bare_list($self, $head, $items, $docs) {
  my @body;
  for my $i (0 .. $#$items) {
    my $item = $items->[$i];
    push @body, hardline() if $i;
    push @body, softline() if $i && $item->{blank};
    push @body, map { [$_, hardline()] } @{$item->{leading}};
    push @body, $docs->[$i], $i < $#$items ? ',' : '';
    push @body,
      map { (line_suffix(" $_"), break_parent()) } @{$item->{trailing}};
  }
  my $beside = !@{$items->[0]{leading}};
  return [
    $head,
    $beside ? (' ', shift(@body), shift(@body)) : (),
    indent([$beside ? () : hardline(), @body]),
    break_parent(),
  ];
}

# HEAD {\n...\n} LIST: the list follows the block's closing line, and breaks
# there on its own
sub _after_closing_line($head, $first, @rest) {
  return [
    $head,
    ' ',
    group([
      $first,
      @rest ? (',', indent([line(), join_docs([',', line()], @rest)])) : (),
    ]),
  ];
}

# EXPR if COND: the modifier moves to the next line when it does not fit.
sub postfix($self, $n) {
  my @all = kids($n);
  my @kids = grep { $_->type ne 'comment' } @all;
  return $self->generic($n) if @kids != 3;
  my ($e, $kw, $c) = @kids;
  my $expr = $self->fmt($e);
  # `$x = $y  ## no critic (...)` before `if`: the comment stays on the
  # expression's line, where Perl::Critic applies it; the modifier follows
  my @comments = grep { $_->type eq 'comment' } @all;
  if (@comments) {
    die { unformattable => 'comment after the modifier' }
      if grep { $_->start_char > $kw->start_char } @comments;
    my @after = map {
      $_->start_row == last_row($e)
        ? line_suffix(' ' . $_->text)
        : indent([hardline(), $_->text])
    } @comments;
    return [
      $expr,
      @after,
      break_parent(),
      indent([hardline(), $kw->text, ' ', $self->fmt($c)]),
    ];
  }
  # f($_) for LIST: the list breaks like one after a name
  my $modifier =
    $kw->text =~ /^for(?:each)?$/
      ? $self->bare_list_doc($kw->text, [$c])
      : [$kw->text, ' ', $self->fmt($c)];
  return group([$expr, indent([line(), $modifier])]) if !_ends_in_list($e);
  my $below = [$expr, group(indent([hardline(), $modifier]))];
  # A modifier that must break goes below, as when it breaks for its length
  return conditional_group($below, [$expr, ' ', $modifier])
    if will_break($modifier);
  # foo(sub {\n ...\n}) if COND: the modifier follows the closing line, also
  # when the list breaks for its length. After anything else it goes below.
  return conditional_group([$expr, ' ', $modifier], $below, [
    $expr,
    ' ',
    $modifier,
  ]);
}

# The statement ends in a list or block: itself, assigned, returned or as
# the last argument of a name. Not when an operator chain or a method chain
# too long for one line breaks before: there the modifier would hide at the
# end of the last line.
sub _ends_in_list($n) {
  while (
    $n->type =~
    /^(?:assignment|return|ambiguous_function_call|list)_expression$/
  ) {
    # return (...)
    return !!1
      if $n->type eq 'return_expression' &&
        (return_commented($n) || grep { returned_by($_) } return_value($n));
    $n = (kids($n))[-1];
  }
  my $t = $n->type;
  return !!1
    if is_call($n) ||
      $t eq 'quoted_word_list' ||
      $t =~
        /^(?:anonymous_(?:hash|array|subroutine)|coderef_call|parenthesized|do|eval)_expression$/;
  return !!0 if $t ne 'method_call_expression' || !is_tok((kids($n))[-1], ')');
  my $calls = 0;
  for (; $n->type eq 'method_call_expression'; $n = (kids($n))[0]) {
    $calls++;
  }
  return $calls <= (short_receiver($n) ? 3 : 2);
}

$PRINTER{postfix_conditional_expression} = \&postfix;
$PRINTER{postfix_loop_expression} = \&postfix;
$PRINTER{postfix_for_expression} = \&postfix;

# --- declarations and control flow -----------------------------------------

# Signature (or prototype) and attributes after `sub`/`sub NAME`.
sub _sub_parts($self, $n, $mode, %opt) {
  my @out;
  my $gap = ' ';
  for my $k (kids($n)) {
    my $t = $k->type;
    if    ($t eq 'block')     { push @out, ' ', $self->block($k, $mode, %opt) }
    elsif ($t eq 'signature') {
      # A hugged sub keeps its signature on the line, like Prettier's
      # parameters of a hugged function: if it does not fit, nothing is hugged.
      push @out, $gap, $opt{break} ? flat_doc($self->fmt($k)) : $self->fmt($k);
    }
    elsif (!@out && !$k->is_named) { push @out, $k->text }    # sub, method
    elsif (is_tok($k, ':'))   { push @out, ' :' }
    elsif (is_tok($k, ';'))   { push @out, ';' }    # sub f($$);
    elsif ($t eq 'attrlist')  { push @out, $k->text }
    else                      { push @out, $gap, $self->fmt($k) }
    # As Prettier's function add(x) and function (x): the parameters of a
    # named sub follow its name, those of an anonymous one a space
    $gap = $t eq 'bareword' ? '' : ' ';
  }
  return \@out;
}

sub anon_sub($self, $n, %opt) {
  return $self->_sub_parts($n, 'flat_ok', %opt);
}

$PRINTER{anonymous_subroutine_expression} = sub ($self, $n) {
  $self->anon_sub($n);
};
$PRINTER{subroutine_declaration_statement} = sub ($self, $n) {
  return $self->_sub_parts($n, 'always');
};
$PRINTER{method_declaration_statement} =
  $PRINTER{subroutine_declaration_statement};
$PRINTER{anonymous_method_expression} =
  $PRINTER{anonymous_subroutine_expression};

# if/unless/elsif/else: `} elsif (...) {` and `} else {` cuddled.
sub _conditional($self, $n) {
  my @out;
  my @kids = kids($n);
  while (my $k = shift @kids) {
    my $t = $k->type;
    if (is_tok($k, '(')) {
      my @cond;
      push @cond, shift @kids while @kids && !is_tok($kids[0], ')');
      shift @kids;
      die { unformattable => 'condition' } if @cond != 1;
      push @out,
        ' ',
        group([
          '(',
          indent([softline(), $self->fmt($cond[0])]),
          softline(),
          ')',
        ]);
    } elsif ($t eq 'block') {
      push @out, ' ', $self->block($k, 'always');
    } elsif ($k->is_named && ($t eq 'elsif' || $t eq 'else')) {
      push @out, ' ', $self->_conditional($k);
    } elsif (!$k->is_named) {
      push @out, $k->text;
    } else {
      die { unformattable => "unexpected $t in if" };
    }
  }
  return \@out;
}
$PRINTER{conditional_statement} = \&_conditional;
$PRINTER{elsif} = \&_conditional;
$PRINTER{else} = \&_conditional;

$PRINTER{loop_statement} = \&_conditional;

# for my $x (LIST) {...}: the list breaks like a call's arguments. The
# variables of `for my ($k, $v) (%h)` stay on the line.
$PRINTER{for_statement} = sub ($self, $n) {
  my @kids = kids($n);
  my ($open) = grep { is_tok($kids[$_], '(') } reverse 0 .. $#kids;
  my ($close) = grep { is_tok($kids[$_], ')') } reverse 0 .. $#kids;
  return $self->generic($n)
    if !defined $open ||
      $close < $open ||
      $kids[-1]->type ne 'block' ||
      grep { $_->type eq 'comment' } @kids[0 .. $open];
  my $head = '';
  for my $k (@kids[0 .. $open - 1]) {
    my $tight =
      $head eq '' || $head =~ /\($/ || is_tok($k, ',') || is_tok($k, ')');
    $head .= ($tight ? '' : ' ') . $k->text;
  }
  return [
    $head,
    ' ',
    $self->list_doc(
      '(',
      ')',
      [@kids[$open + 1 .. $close - 1]],
      trailing_comma => 1,
      hug => 1,
    ),
    ' ',
    $self->block($kids[-1], 'always'),
  ];
};

$PRINTER{map_grep_expression} = sub ($self, $n) {
  return $self->generic($n) if !is_stage($n);
  return $self->stages($n);
};
$PRINTER{sort_expression} = $PRINTER{map_grep_expression};

sub _kw_block($self, $n) {
  my @kids = kids($n);
  return $self->generic($n) if @kids != 2 || $kids[1]->type ne 'block';
  return [$kids[0]->text, ' ', $self->block($kids[1], 'flat_ok')];
}
$PRINTER{do_expression} = \&_kw_block;
$PRINTER{eval_expression} = \&_kw_block;

# use Module VERSION LIST;
$PRINTER{use_statement} = sub ($self, $n) {
  my @list = grep { !is_tok($_, ';') } kids($n);
  my @head = splice @list, 0, 2;
  # A version follows the module without a comma, a list's first item with one
  push @head, shift @list
    if @list &&
      $list[0]->type =~ /^(?:number|version)$/ &&
      !(@list > 1 && is_tok($list[1], ','));
  my $head = join ' ', map { $_->text } @head;
  return [$head, ';'] if !@list;
  return [$self->bare_list_doc($head, \@list), ';'];
};

# my ($a, @b): the list breaks like any other.
$PRINTER{variable_declaration} = sub ($self, $n) {
  my @kids = kids($n);
  # my ($x) :shared: attributes are rare enough for generic printing
  return $self->generic($n)
    if !grep { is_tok($_, '(') } @kids or !is_tok($kids[-1], ')');
  my @head;
  push @head, (shift @kids)->text while @kids && !is_tok($kids[0], '(');
  return [
    join(' ', @head),
    ' ',
    $self->list_doc('(', ')', [inside($n, '(', ')')], trailing_comma => 1),
  ];
};

1;
