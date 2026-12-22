.PHONY: test ui extended prepare
prepare:
	bash Tools/prepare.sh
test:
	bash Tests/Flight/policy.sh
	bash Tests/Flight/Session.sh
	bash Tests/Flight/Screens.sh
	bash Tests/Flight/receipts.sh
	bash Tests/Route/run.sh
	bash Tests/Flight/Startup.sh
ui:
	bash Tests/Flight/run.sh
extended:
	bash Tests/Flight/Assets.sh
	bash Tests/Flight/Applications.sh
	bash Tests/Flight/NativeImage.sh
	bash Tests/Flight/NativeReach.sh
