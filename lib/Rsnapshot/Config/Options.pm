package Rsnapshot::Config::Options;
use Agentic::Strict;
use Rsnapshot::State ();
use Rsnapshot::Log ();
use Rsnapshot::Path ();
use Rsnapshot::Value ();
our $VERSION = '0.01';

# Per-backup-point options: the third field of a "backup" line,
# e.g. include=*.log,exclude=*.tmp,one_fs=1.

my @BACKUP_OPT_DISABLED = qw(cmd_preexec cmd_postexec cmd_ssh cmd_rsync verbose loglevel);

my %BACKUP_OPT_VALIDATE = (
	one_fs => sub {
		my ( $state, $value ) = @_;
		return Rsnapshot::Value::is_boolean($value) ? 1 : 0;
	},
	rsync_short_args => sub {
		my ( $state, $value ) = @_;
		return 1 if 0 != Rsnapshot::Value::is_valid_rsync_short_args($value);
		Rsnapshot::Log::print_err( $state, "rsync_short_args \"$value\" not in correct format", 2 );
		return 0;
	},
	include_file => sub { return _backup_opt_check_file( $_[0], 'include_file', $_[1] ) },
	exclude_file => sub { return _backup_opt_check_file( $_[0], 'exclude_file', $_[1] ) },
);

my %BACKUP_OPT_COERCE = (
	include => sub {
		my ( $value, $parsed, $scratch ) = @_;
		$scratch->{include_args} = _append_arg( $scratch->{include_args}, "--include=$value" );
		delete $parsed->{include};
		return;
	},
	exclude => sub {
		my ( $value, $parsed, $scratch ) = @_;
		$scratch->{include_args} = _append_arg( $scratch->{include_args}, "--exclude=$value" );
		delete $parsed->{exclude};
		return;
	},
	include_file => sub {
		my ( $value, $parsed, $scratch ) = @_;
		$scratch->{include_file_args} = _append_arg( $scratch->{include_file_args}, "--include-from=$value" );
		delete $parsed->{include_file};
		return;
	},
	exclude_file => sub {
		my ( $value, $parsed, $scratch ) = @_;
		$scratch->{include_file_args} = _append_arg( $scratch->{include_file_args}, "--exclude-from=$value" );
		delete $parsed->{exclude_file};
		return;
	},
);

sub parse_backup_opts {
	my $state = shift(@_);
	my $opts_str = shift(@_);

	return (undef) unless defined($opts_str);
	return (undef) unless $opts_str;

	my %parsed_opts;
	my %scratch = ( include_args => undef, include_file_args => undef );

	for my $pair ( split( /,/, $opts_str ) ) {
		my $ok = _parse_one_backup_option( $state, $pair, \%parsed_opts, \%scratch );
		return (undef) unless $ok;
	}

	_merge_include_args( $state, \%parsed_opts, \%scratch );

	return %parsed_opts ? ( \%parsed_opts ) : (undef);
}

# one "name=value" pair: store it, validate it, fold include/exclude into the
# rsync arguments
sub _parse_one_backup_option {
	my ( $state, $pair, $parsed_ref, $scratch_ref ) = @_;

	my ( $name, $value, $additive ) = _backup_opt_pair($pair);
	return 0 unless defined $name;

	$parsed_ref->{ ( $additive ? 'extra_' : '' ) . $name } = $value;

	return 0 if grep { $_ eq $name } @BACKUP_OPT_DISABLED;
	return 0 unless _backup_opt_valid( $state, $name, $value, $parsed_ref );

	my $coerce = $BACKUP_OPT_COERCE{$name};
	$coerce->( $value, $parsed_ref, $scratch_ref ) if $coerce;

	return 1;
}

sub _backup_opt_pair {
	my $pair = shift;

	my $additive = 0;
	if ( $pair =~ /^\+/ ) {
		$additive = 1;
		$pair =~ s/^.//;
	}

	my ( $name, $value ) = split( /=/, $pair, 2 );
	return () unless defined($name) && defined($value);

	$name  =~ s/\s+//go;
	$value =~ s/^\s{0,}//o;
	$value =~ s/\s{0,}$//o;

	return ( $name, $value, $additive );
}

sub _backup_opt_valid {
	my $state = shift(@_);
	my ( $name, $value, $parsed_ref ) = @_;

	if ( $name eq 'include' || $name eq 'exclude' ) {
		$parsed_ref->{$name} = $value;    # coerce() reads it from here
	}

	my $validator = $BACKUP_OPT_VALIDATE{$name};
	return 1 unless $validator;

	return $validator->( $state, $value );
}

sub _backup_opt_check_file {
	my $state = shift(@_);
	my ( $name, $value ) = @_;

	if ( 0 == Rsnapshot::Path::is_real_local_abs_path($value) ) {
		Rsnapshot::Log::Rsnapshot::Log::print_err( $state,  $state, "$name $value must be a valid absolute path", 2);
		return 0;
	}
	if ( 1 == Rsnapshot::Path::is_directory_traversal($value) ) {
		Rsnapshot::Log::Rsnapshot::Log::print_err( $state,  $state, "Directory traversal attempted in $value", 2);
		return 0;
	}
	if ( (-e "$value") && (!-f "$value") ) {
		Rsnapshot::Log::Rsnapshot::Log::print_err( $state,  $state, "$name $value exists, but is not a file", 2);
		return 0;
	}
	if ( !-r "$value" ) {
		Rsnapshot::Log::Rsnapshot::Log::print_err( $state,  $state, "$name $value exists, but is not readable", 2);
		return 0;
	}

	return 1;
}

sub _merge_include_args {
	my $state = shift(@_);
	my ( $parsed, $scratch ) = @_;
	my $config = $state->config;

	my $include_args      = $scratch->{include_args};
	my $include_file_args = $scratch->{include_file_args};

	return unless defined($include_args) || defined($include_file_args);

	if ( !defined( $parsed->{rsync_long_args} ) ) {
		$parsed->{rsync_long_args} = defined( $config->{'rsync_long_args'} )
			? $config->{'rsync_long_args'}
			: $state->default_rsync_long_args;
	}

	$parsed->{rsync_long_args} .= " $include_args"      if defined $include_args;
	$parsed->{rsync_long_args} .= " $include_file_args" if defined $include_file_args;

	return;
}

sub _append_arg {
	my ( $current, $arg ) = @_;
	return defined $current ? "$current $arg" : $arg;
}

1;
