PRIV_DIR = priv
NIF = $(PRIV_DIR)/hid_reader.so
CRATE_DIR = native/hid_reader

# cargo isn't always on PATH (default rustup install puts it in ~/.cargo/bin)
CARGO ?= $(shell command -v cargo 2>/dev/null || echo $(HOME)/.cargo/bin/cargo)

# cdylib is named .dylib on macOS, but :erlang.load_nif expects .so everywhere
ifeq ($(shell uname -s),Darwin)
CDYLIB = $(CRATE_DIR)/target/release/libhid_reader.dylib
else
CDYLIB = $(CRATE_DIR)/target/release/libhid_reader.so
endif

all: $(NIF)

$(NIF): $(CRATE_DIR)/Cargo.toml $(wildcard $(CRATE_DIR)/Cargo.lock) $(wildcard $(CRATE_DIR)/src/*.rs)
	cd $(CRATE_DIR) && $(CARGO) build --release
	mkdir -p $(PRIV_DIR)
	cp $(CDYLIB) $(NIF)

clean:
	cd $(CRATE_DIR) && $(CARGO) clean
	rm -f $(NIF)
