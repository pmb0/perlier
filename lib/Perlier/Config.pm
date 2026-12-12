package Perlier::Config;
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);

# The one setting perlier has, the line width: PERLIER_PRINT_WIDTH, else
# max_line_length from .editorconfig, as EditorConfig reads it, else 80.
# .editorconfig is what editors already read for the width, so a project
# keeps it in one place for all its languages.

use Cwd ();
use File::Basename qw(basename dirname);
use File::Spec;
use List::Util ();
use Perlier::Glob qw(glob_regex);
use Time::HiRes ();

my %DEFAULTS = (print_width => 80);

# Files of a project share their configuration: what exists where is looked
# up once per directory, as Prettier does. A changed file is read again;
# clear_cache forgets which exist.
my (%exists, %read, %legacy);

sub clear_cache() {
  %exists = %read = %legacy = ();
  return;
}

# All layout options, the defaults where %opt has none; dies on others
sub layout(%opt) {
  for my $key (sort keys %opt) {
    die "unknown option '$key'\n" if !exists $DEFAULTS{$key};
    $opt{$key} = _positive($opt{$key}) // die "$key: not a positive integer\n";
  }
  return (%DEFAULTS, %opt);
}

# The options for $file, from the environment and its .editorconfig
sub for_file($file) {
  my $env = from_env();
  return $env if %$env;
  my $width = editorconfig_width($file);
  return defined $width ? { print_width => $width } : {};
}

sub from_env() {
  my $width = $ENV{PERLIER_PRINT_WIDTH};
  return {} if !defined $width || $width eq '';
  return {
    print_width =>
      _positive($width) // die "PERLIER_PRINT_WIDTH: not a positive integer\n",
  };
}

# max_line_length of the .editorconfig sections that match $file: the
# nearest file's last matching section wins, up to a file with
# `root = true`. Undef where none sets it, or it is `off` or `unset`.
sub editorconfig_width($file) {
  my $path = _real_path($file);
  for my $config (_found('.editorconfig', dirname($path))) {
    my $ec = _read($config);
    my $rel = File::Spec->abs2rel($path, dirname($config));
    for my $section (reverse @{$ec->{sections}}) {
      my ($re, $width) = @$section;
      return $width || undef if $rel =~ $re;
    }
    last if $ec->{root};
  }
  return undef;
}

# The nearest .prettierrc or .perlierrc above $file that sets an option
# perlier once read, if any: they are no longer read, which their authors
# should learn. Text, not parsed: no YAML parser for a warning.
my @LEGACY = map {
  my $name = $_;
  map { "$name$_" } '', '.json', '.yaml', '.yml';
} qw(.perlierrc .prettierrc);
my $LEGACY_KEYS = qr/
  \b(?:printWidth|tabWidth|useTabs|trailingComma|bracketSpacing|endOfLine
  |includePaths)\b
/x;

sub legacy_config($file) {
  my $dir = dirname(_real_path($file));
  my $found =
    $legacy{$dir} //= [
      # Only a warning: a file it cannot read is not worth stopping for
      List::Util::first { (eval { _read_text($_) } // '') =~ $LEGACY_KEYS }
        map {
          my $d = $_;
          map { _found_in($d, $_) } @LEGACY;
        }
        _ancestors($dir),
    ];
  return $found->[0];
}

# The file's path with its directory resolved: `..` and symbolic links
sub _real_path($file) {
  my $dir =
    Cwd::abs_path(dirname(File::Spec->rel2abs($file))) //
    die "$file: no such directory\n";
  return File::Spec->catfile($dir, basename($file));
}

# The files called $name in $dir and above it, nearest first
sub _found($name, $dir) {
  return map { _found_in($_, $name) } _ancestors($dir);
}

sub _found_in($dir, $name) {
  my $file = File::Spec->catfile($dir, $name);
  # -f is undef for a missing file, which //= would not keep
  return ($exists{$file} //= !!-f $file) ? $file : ();
}

sub _ancestors($dir) {
  my @dirs = ($dir);
  while ((my $up = dirname($dirs[-1])) ne $dirs[-1]) {
    push @dirs, $up;
  }
  return @dirs;
}

sub _read($file) {
  my $stamp = join ',', (Time::HiRes::stat($file))[1, 7, 9];
  my $cached = $read{$file};
  return $cached->[1] if $cached && $cached->[0] eq $stamp;
  my $data = _parse_editorconfig(_read_text($file));
  $read{$file} = [$stamp, $data];
  return $data;
}

sub _read_text($file) {
  open my $fh, '<:raw', $file or die "$file: $!\n";
  local $/;
  return scalar(<$fh>) // '';
}

# { root => whether the search stops here, sections => [[regex of the
# paths it matches, relative to the file; max_line_length, 0 for off]] },
# only the sections that set max_line_length. What EditorConfig would not
# read, an invalid value or glob, is skipped, as editors skip it.
sub _parse_editorconfig($text) {
  my %ec = (root => !!0, sections => []);
  my $section;
  for (split /\r?\n/, $text =~ s/\A\x{EF}\x{BB}\x{BF}//r) {
    next if /\A\s*(?:[#;]|\z)/;
    if (/\A\s*\[(.*)\]\s*\z/) {
      $section = $1;
      next;
    }
    my ($key, $value) = /\A\s*([^=]*?)\s*=\s*(.*?)\s*\z/ or next;
    ($key, $value) = (lc $key, lc $value);
    if (!defined $section) {
      $ec{root} = $value eq 'true' if $key eq 'root';
      next;
    }
    next if $key ne 'max_line_length';
    my $width = $value =~ /\A(?:off|unset)\z/ ? 0 : _positive($value);
    my $re = _section_regex($section);
    push @{$ec{sections}}, [$re, $width] if defined $width && $re;
  }
  return \%ec;
}

# A glob without a slash matches the file name in any directory; with one,
# the path from the .editorconfig's directory. Unlike EditorConfig, `{a}`
# is a group, not literal, and `{1..3}` is not a range: rare in sections.
sub _section_regex($glob) {
  $glob = $glob =~ m{/} ? $glob =~ s{\A/}{}r : "**/$glob";
  return eval { glob_regex($glob) };
}

sub _positive($v) {
  return defined $v && !ref $v && $v =~ /\A[1-9][0-9]*\z/ ? 0 + $v : undef;
}

1;
