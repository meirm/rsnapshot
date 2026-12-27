package Rsnapshot::Config::Directives::Flags;
use Agentic::Strict;
use Rsnapshot::State ();
use Rsnapshot::Config::Error ();
use Rsnapshot::Value ();
use Rsnapshot::Path ();
use Rsnapshot::Config::Commands ();

our $VERSION = '0.01';

sub _cfg_directive_interval {
	my $state = shift(@_);
	my ( $var, $value, $value2, $value3, $line, $file_line_num ) = @_;

	return 0 unless _interval_values_ok( $state, $var, $value, $value2, $line, $file_line_num );

	push( @{ $state->intervals }, { interval => $value, number => $value2 } );

	return 1;
}

# one retention level: $var (interval or retain) must be an alphanumeric name
# that is not a reserved word, $value2 a positive integer
sub _interval_values_ok {
	my ( $state, $var, $value, $value2, $line, $file_line_num ) = @_;

	return 0 unless _interval_name_ok( $state, $var, $value, $line, $file_line_num );
	return 0 unless _interval_number_ok( $state, $value, $value2, $line, $file_line_num );

	return 1;
}

# the interval name: present, alphanumeric, not a reserved word
sub _interval_name_ok {
	my ( $state, $var, $value, $line, $file_line_num ) = @_;

	if ( !defined($value) ) {
		Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - $var can not be blank" );
		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			"$line - \"$value\" is not a valid $var name, must be alphanumeric characters only" );
		return 0;
	}

	for my $word ( @{ $state->reserved_words } ) {
		next unless $value eq $word;
		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			"$line - \"$value\" is not a valid interval name, reserved word conflict" );
	}

	if ( $value !~ m/^[\w\d]+$/ ) {
		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			"$line - \"$value\" is not a valid $var name, must be alphanumeric characters only" );
		return 0;
	}

	return 1;
}

# the retention count: present, an integer, at least 1
sub _interval_number_ok {
	my ( $state, $value, $value2, $line, $file_line_num ) = @_;

	if ( !defined($value2) ) {
		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			"$line - \"$value\" number can not be blank" );
		return 0;
	}

	if ( $value2 !~ m/^\d+$/ ) {
		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			"$line - \"$value2\" is not a legal value for a retention count" );
		return 0;
	}

	if ( $value2 <= 0 ) {
		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			"$line - \"$value\" must be at least 1 or higher" );
		return 0;
	}

	return 1;
}

sub _cfg_directive_link_dest {
	my $state = shift(@_);
	my ($var, $value, $value2, $value3, $line, $file_line_num) = @_;
	my $line_syntax_ok = 0;

		if (!defined($value)) {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - link_dest can not be blank");
		return $line_syntax_ok;
		}
		if (!Rsnapshot::Value::is_boolean($value)) {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num,
				"$line - \"$value\" is not a legal value for link_dest, must be 0 or 1 only");
		return $line_syntax_ok;
		}

		$state->set_link_dest($value);
		$line_syntax_ok = 1;
		return $line_syntax_ok;

	return $line_syntax_ok;
}

sub _cfg_directive_no_create_root {
	my $state = shift(@_);
	my $config = $state->config;
	my ($var, $value, $value2, $value3, $line, $file_line_num) = @_;
	my $line_syntax_ok = 0;

		if (defined($value)) {
			if ('1' eq $value) {
				$config->{'no_create_root'} = 1;
		$line_syntax_ok = 1;
		return $line_syntax_ok;
			}
			elsif ('0' eq $value) {
				$config->{'no_create_root'} = 0;
		$line_syntax_ok = 1;
		return $line_syntax_ok;
			}
			else {
				Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - no_create_root must be set to either 1 or 0");
		return $line_syntax_ok;
			}
		}

	return $line_syntax_ok;
}

sub _cfg_directive_one_fs {
	my $state = shift(@_);
	my ($var, $value, $value2, $value3, $line, $file_line_num) = @_;
	my $line_syntax_ok = 0;

		if (!defined($value)) {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - one_fs can not be blank");
		return $line_syntax_ok;
		}
		if (!Rsnapshot::Value::is_boolean($value)) {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num,
				"$line - \"$value\" is not a legal value for one_fs, must be 0 or 1 only");
		return $line_syntax_ok;
		}

		$state->set_one_fs($value);
		$line_syntax_ok = 1;
		return $line_syntax_ok;

	return $line_syntax_ok;
}

sub _cfg_directive_rsync_numtries {
	my $state = shift(@_);
	my ($var, $value, $value2, $value3, $line, $file_line_num) = @_;
	my $line_syntax_ok = 0;

		if (!defined($value)) {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - rsync_numtries can not be blank");
		return $line_syntax_ok;
		}
		if (!Rsnapshot::Value::is_valid_rsync_numtries($value)) {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num,
				"$line - \"$value\" is not a legal value for rsync_numtries, must be greater than or equal to 1");
		return $line_syntax_ok;
		}

		$state->set_rsync_numtries(int($value));
		$line_syntax_ok = 1;
		return $line_syntax_ok;

	return $line_syntax_ok;
}

sub _cfg_directive_rsync_wait_between_tries {
	my $state = shift(@_);
	my ($var, $value, $value2, $value3, $line, $file_line_num) = @_;
	my $line_syntax_ok = 0;

		if (!defined($value)) {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - rsync_wait_between_tries can not be blank");
		return $line_syntax_ok;
		}

		if (!Rsnapshot::Value::is_integer($value)) {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - rsync_wait_between_tries must be an integer");
		return $line_syntax_ok;
		}

		$state->set_rsync_wait_between_tries(int($value));
		if ($state->rsync_wait_between_tries < 0) {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num,
				"$line - \"$value\" is not a legal value for rsync_wait_between_tries, must be greater than or equal to 0");
		return $line_syntax_ok;
		}

		$line_syntax_ok = 1;
		return $line_syntax_ok;

	return $line_syntax_ok;
}

sub _cfg_directive_stop_on_stale_lockfile {
	my $state = shift(@_);
	my ($var, $value, $value2, $value3, $line, $file_line_num) = @_;
	my $line_syntax_ok = 0;

		if (!defined($value)) {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - stop_on_stale_lockfile can not be blank");
		return $line_syntax_ok;
		}
		if (!Rsnapshot::Value::is_boolean($value)) {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num,
				"$line - \"$value\" is not a legal value for stop_on_stale_lockfile, must be 0 or 1 only");
		return $line_syntax_ok;
		}

		$state->set_stop_on_stale_lockfile($value);
		$line_syntax_ok = 1;
		return $line_syntax_ok;

	return $line_syntax_ok;
}

sub _cfg_directive_sync_first {
	my $state = shift(@_);
	my $config = $state->config;
	my ($var, $value, $value2, $value3, $line, $file_line_num) = @_;
	my $line_syntax_ok = 0;

		if (defined($value)) {
			if ('1' eq $value) {
				$config->{'sync_first'} = 1;
		$line_syntax_ok = 1;
		return $line_syntax_ok;
			}
			elsif ('0' eq $value) {
				$config->{'sync_first'} = 0;
		$line_syntax_ok = 1;
		return $line_syntax_ok;
			}
			else {
				Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - sync_first must be set to either 1 or 0");
		return $line_syntax_ok;
			}
		}

	return $line_syntax_ok;
}

sub _cfg_directive_use_lazy_deletes {
	my $state = shift(@_);
	my ($var, $value, $value2, $value3, $line, $file_line_num) = @_;
	my $line_syntax_ok = 0;

		if (!defined($value)) {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - use_lazy_deletes can not be blank");
		return $line_syntax_ok;
		}
		if (!Rsnapshot::Value::is_boolean($value)) {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num,
				"$line - \"$value\" is not a legal value for use_lazy_deletes, must be 0 or 1 only");
		return $line_syntax_ok;
		}

		if (1 == $value) { $state->set_use_lazy_deletes(1); }
		$line_syntax_ok = 1;
		return $line_syntax_ok;

	return $line_syntax_ok;
}

1;
