package Rsnapshot::Config::Directives::Paths;
use Agentic::Strict;
use Rsnapshot::State ();
use Rsnapshot::Config::Error ();
use Rsnapshot::Value ();
use Rsnapshot::Path ();
use Rsnapshot::Config::Commands ();

our $VERSION = '0.01';

sub _cfg_directive_snapshot_root {
	my $state = shift(@_);
	my $config = $state->config;
	my ( $var, $value, $value2, $value3, $line, $file_line_num ) = @_;

	return 0 unless _snapshot_root_ok( $state, $value, $line, $file_line_num );

	# trailing slashes are added back where they are needed
	$config->{'snapshot_root'} = Rsnapshot::Path::remove_trailing_slash($value);
	return 1;
}

# snapshot_root must be a local absolute path, and if it already exists it must
# be a readable (and, unless we are only measuring, writable) directory
sub _snapshot_root_ok {
	my ( $state, $value, $line, $file_line_num ) = @_;

	if ( 0 == Rsnapshot::Path::is_valid_local_abs_path($value) ) {
		my $remote = Rsnapshot::Path::is_ssh_path($value)
			|| Rsnapshot::Path::is_anon_rsync_path($value)
			|| Rsnapshot::Path::is_cwrsync_path($value);

		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			$remote
			? "$line - snapshot_root must be a local path - you cannot have a remote snapshot_root"
			: "$line - snapshot_root must be a full path" );
		return 0;
	}

	return 1 unless -e $value;

	return _snapshot_root_existing_ok( $state, $value, $line, $file_line_num );
}

# an existing snapshot_root must be a readable directory, writable unless we
# are only measuring with 'du'
sub _snapshot_root_existing_ok {
	my ( $state, $value, $line, $file_line_num ) = @_;

	if ( !-d $value ) {
		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			"$line - snapshot_root must be a directory" );
		return 0;
	}

	if ( !-r $value ) {
		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			"$line - snapshot_root exists but is not readable" );
		return 0;
	}

	if ( $state->command ne 'du' && !-w $value ) {
		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			"$line - snapshot_root exists but is not writable" );
		return 0;
	}

	return 1;
}

sub _cfg_directive_lockfile {
	my $state = shift(@_);
	my $config = $state->config;
	my ($var, $value, $value2, $value3, $line, $file_line_num) = @_;
	my $line_syntax_ok = 0;

		if (!defined($value)) { Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - lockfile can not be blank"); }
		if (0 == Rsnapshot::Path::is_valid_local_abs_path("$value")) {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - lockfile must be a full path");
		return $line_syntax_ok;
		}
		$config->{'lockfile'} = $value;
		$line_syntax_ok = 1;
		return $line_syntax_ok;

	return $line_syntax_ok;
}

sub _cfg_directive_logfile {
	my $state = shift(@_);
	my $config = $state->config;
	my ($var, $value, $value2, $value3, $line, $file_line_num) = @_;
	my $line_syntax_ok = 0;

		if (0 == Rsnapshot::Path::is_valid_local_abs_path($value)) {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - logfile must be a valid absolute path");
		return $line_syntax_ok;
		}
		elsif (1 == Rsnapshot::Path::is_directory_traversal($value)) {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - Directory traversal attempted in $value");
		return $line_syntax_ok;
		}
		elsif ((-e "$value") && (!-f "$value") && (!-p "$value")) {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - logfile $value exists, but is not a file");
		return $line_syntax_ok;
		}
		else {
			$config->{'logfile'} = $value;
		$line_syntax_ok = 1;
		return $line_syntax_ok;
		}

	return $line_syntax_ok;
}

sub _cfg_directive_include_conf {
	my $state = shift(@_);
	my ($var, $value, $value2, $value3, $line, $file_line_num) = @_;
	my $line_syntax_ok = 0;

		$value =~ /^`(.*)`$/;
		if (   (defined($value) && -f $value && -r $value)
			|| (defined($1) && Rsnapshot::Path::is_valid_script($1))) {
		$line_syntax_ok = 1;
			Rsnapshot::Config::Parser::parse_config_file( $state,  $state, $value);
		}
		else {
			if (defined($1)) {
				Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - not a valid script: '$1'");
			}
			else {
				Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - can't find or read file '$value'");
			}
		return $line_syntax_ok;
		}

	return $line_syntax_ok;
}

sub _cfg_directive_config_version {
	my $state = shift(@_);
	my $config = $state->config;
	my ($var, $value, $value2, $value3, $line, $file_line_num) = @_;
	my $line_syntax_ok = 0;

		if (defined($value)) {

			# right now 1.2 is the only possible value
			if ('1.2' eq $value) {
				$config->{'config_version'} = $value;
		$line_syntax_ok = 1;
		return $line_syntax_ok;
			}
			else {
				Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - config_version not recognized!");
		return $line_syntax_ok;
			}
		}
		else {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - config_version not defined!");
		return $line_syntax_ok;
		}

	return $line_syntax_ok;
}

1;
