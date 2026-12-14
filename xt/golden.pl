#!/usr/bin/env perl
# Golden outputs for refactoring: formats the corpus, perlier's own t/ and
# lib/ and any directories given at print widths 40, 80 and 120, without
# verification, and either saves the outputs or compares them to saved
# ones. Each output is formatted again and must not change; where it does,
# the second output is kept beside the first (NAME.again), so that
# --compare fails only on instability the saved outputs do not have.
# --save exits 1 when an output is unstable, having saved them all.
# Run after `./Build`:
#   perl -Mblib xt/golden.pl --save /tmp/base [DIR ...]
#   perl -Mblib xt/golden.pl --compare /tmp/base [DIR ...]
# Give the same directories, in the same order, to both. A refactoring of
# lib/ changes lib/ as input too: --inputs-from REV takes perlier's own
# inputs from that commit instead of the working tree.
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);
use Encode ();
use File::Basename qw(basename dirname);
use File::Find;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use FindBin;
use Getopt::Long;
use IPC::Run3 qw(run3);
use Perlier;

my @WIDTHS = (40, 80, 120);

GetOptions(
  'save=s' => \my $save,
  'compare=s' => \my $compare,
  'inputs-from=s' => \my $rev,
) or die "usage: $0 --save DIR | --compare DIR [--inputs-from REV] [DIR ...]\n";
die "give exactly one of --save and --compare\n"
  if defined $save == defined $compare;
my $base = $save // $compare;

my $root = "$FindBin::RealBin/..";
my $self = $root;
if (defined $rev) {
  $self = tempdir(CLEANUP => 1);
  run3(
    ['git', '-C', $root, 'archive', $rev, qw(corpus t lib)],
    undef,
    \my $tar,
  );
  run3(['tar', '-x', '-C', $self], \$tar);
  die "cannot take the inputs from $rev\n" if $? || !-d "$self/lib";
}
my %inputs = map { ("self/$_" => "$self/$_") } qw(corpus t lib);
my $n = 0;
# The position keeps two directories of one name apart
$inputs{sprintf 'args/%d-%s', ++$n, basename($_)} = $_ for @ARGV;

my %perlier =
  map { $_ => Perlier->new(verify => 0, print_width => $_) } @WIDTHS;

my (%got, @unstable);
for my $label (sort keys %inputs) {
  my $dir = $inputs{$label};
  die "$dir: not a directory\n" if !-d $dir;
  my @files;
  find(
    {
      no_chdir => 1,
      wanted => sub { push @files, $_ if /\.(?:pm|pl|t|pod)\z/ },
    },
    $dir,
  );
  for my $file (sort @files) {
    my $text = _read($file);
    (my $rel = $file) =~ s{^\Q$dir\E/}{};
    my %opt = (pod => scalar $file =~ /\.pod\z/);
    for my $width (@WIDTHS) {
      my $name = "$label/$rel.w$width";
      my $out = _format($perlier{$width}, $text, %opt);
      $got{$name} = $out;
      my $again = _format($perlier{$width}, $out, %opt);
      next if $again eq $out;
      push @unstable, $name;
      $got{"$name.again"} = $again;
    }
  }
}

say "unstable: $_" for @unstable;
my $bad = 0;
if (defined $save) {
  $bad = @unstable;
  for my $name (sort keys %got) {
    make_path(dirname("$base/$name"));
    _write("$base/$name", $got{$name});
  }
  say scalar(keys %got), " outputs saved to $base";
} else {
  my %want;
  find(
    {
      no_chdir => 1,
      wanted => sub { $want{s{^\Q$base\E/}{}r} = 1 if -f },
    },
    $base,
  );
  my $tmp = tempdir(CLEANUP => 1);
  for my $name (sort keys %{{ %want, %got }}) {
    if (!exists $got{$name}) {
      say "missing: $name";
    } elsif (!$want{$name}) {
      say "new: $name";
    } else {
      next if _read("$base/$name") eq $got{$name};
      _write("$tmp/got", $got{$name});
      run3(['diff', '-u', "$base/$name", "$tmp/got"], undef, \my $diff);
      print "differs: $name\n$diff";
    }
    $bad++;
  }
  say $bad
    ? "$bad differences"
    : 'identical: ' . scalar(keys %got) . ' outputs';
}
exit($bad ? 1 : 0);

# The output, or the error, which is as much a result. Without where it
# was raised: moving code must not count as a difference.
sub _format($perlier, $text, %opt) {
  my $out = eval { ($perlier->format_text($text, %opt))[0] };
  return $out if defined $out;
  my $err = ref $@ eq 'HASH' ? $@->{unformattable} : $@;
  return 'ERROR: ' . ($err =~ s/ at \S+ line \d+\.?\n?\z//r);
}

sub _read($file) {
  open my $fh, '<:raw', $file or die "$file: $!\n";
  my $bytes = do {
    local $/;
    <$fh>;
  };
  my $copy = $bytes;
  return (
    eval { Encode::decode('UTF-8', $copy, Encode::FB_CROAK()) } //
    Encode::decode('latin1', $bytes)
  );
}

sub _write($file, $text) {
  open my $fh, '>:raw', $file or die "$file: $!\n";
  print {$fh} Encode::encode('UTF-8', $text);
}
