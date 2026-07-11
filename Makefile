PRIV_DIR = priv
HID_READER = $(PRIV_DIR)/hid_reader
SRC = c_src/hid_reader.c

HIDAPI_CFLAGS := $(shell pkg-config --cflags hidapi 2>/dev/null || echo "-I/opt/homebrew/include -I/usr/local/include")
HIDAPI_LIBS   := $(shell pkg-config --libs   hidapi 2>/dev/null || echo "-L/opt/homebrew/lib -L/usr/local/lib -lhidapi")

all: $(HID_READER)

$(HID_READER): $(SRC)
	mkdir -p $(PRIV_DIR)
	$(CC) -O2 $(HIDAPI_CFLAGS) -o $@ $< $(HIDAPI_LIBS)

clean:
	rm -f $(HID_READER)
