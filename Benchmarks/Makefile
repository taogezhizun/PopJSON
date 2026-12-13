.PHONY: all fixtures clean benchmark

FIXTURES_DIR := Fixtures

all: fixtures

fixtures: $(FIXTURES_DIR)/twitter.json $(FIXTURES_DIR)/citm_catalog.json $(FIXTURES_DIR)/canada.json $(FIXTURES_DIR)/tokenizer.json

$(FIXTURES_DIR)/twitter.json:
	@mkdir -p $(FIXTURES_DIR)
	curl -fsSL "https://raw.githubusercontent.com/miloyip/nativejson-benchmark/master/data/twitter.json" -o "$@"

$(FIXTURES_DIR)/citm_catalog.json:
	@mkdir -p $(FIXTURES_DIR)
	curl -fsSL "https://raw.githubusercontent.com/miloyip/nativejson-benchmark/master/data/citm_catalog.json" -o "$@"

$(FIXTURES_DIR)/canada.json:
	@mkdir -p $(FIXTURES_DIR)
	curl -fsSL "https://raw.githubusercontent.com/miloyip/nativejson-benchmark/master/data/canada.json" -o "$@"

$(FIXTURES_DIR)/tokenizer.json:
	@mkdir -p $(FIXTURES_DIR)
	curl -fsSL "https://huggingface.co/mlx-community/Qwen3-0.6B-Base-DQ5/resolve/main/tokenizer.json" -o "$@"

clean:
	rm -rf $(FIXTURES_DIR)

benchmark: fixtures
	swift run -c release PopJSONBenchmark
